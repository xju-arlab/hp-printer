using System.Runtime.InteropServices;

namespace ICTHubPrinter.Setup;

internal sealed record SpoolerJob(
    int JobId,
    string Name,
    int State,
    DateTimeOffset SubmittedUtc,
    uint RawStatus)
{
    public bool Outstanding => State is 3 or 4 or 5 or 6;
    public bool InProgress => State is 3 or 5;
}

internal sealed record SpoolerSnapshot(bool Exists, bool Paused, List<SpoolerJob> Jobs);

internal static class PrintSpooler
{
    private const uint PrinterStatusPaused = 0x00000001;
    private const uint PrinterControlResume = 2;

    private const uint JobControlCancel = 3;
    private const uint JobControlDelete = 5;

    private const uint JobStatusPaused = 0x00000001;
    private const uint JobStatusError = 0x00000002;
    private const uint JobStatusDeleting = 0x00000004;
    private const uint JobStatusSpooling = 0x00000008;
    private const uint JobStatusPrinting = 0x00000010;
    private const uint JobStatusOffline = 0x00000020;
    private const uint JobStatusPaperOut = 0x00000040;
    private const uint JobStatusPrinted = 0x00000080;
    private const uint JobStatusDeleted = 0x00000100;
    private const uint JobStatusBlockedDevQ = 0x00000200;
    private const uint JobStatusUserIntervention = 0x00000400;
    private const uint JobStatusComplete = 0x00001000;

    private const uint PrinterAccessUse = 0x00000008;
    private const uint PrinterAccessAdminister = 0x00000004;
    private const uint StandardRightsRequired = 0x000F0000;
    private const uint PrinterAllAccess = StandardRightsRequired | PrinterAccessAdminister | PrinterAccessUse;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct PRINTER_DEFAULTS
    {
        public IntPtr pDatatype;
        public IntPtr pDevMode;
        public uint DesiredAccess;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SYSTEMTIME
    {
        public ushort Year;
        public ushort Month;
        public ushort DayOfWeek;
        public ushort Day;
        public ushort Hour;
        public ushort Minute;
        public ushort Second;
        public ushort Milliseconds;

        public DateTimeOffset ToUtcDateTimeOffset()
        {
            if (Year < 2000 || Month is < 1 or > 12 || Day is < 1 or > 31)
                return DateTimeOffset.UtcNow;
            try
            {
                return new DateTimeOffset(Year, Month, Day, Hour, Minute, Second, Milliseconds, TimeSpan.Zero);
            }
            catch (ArgumentOutOfRangeException)
            {
                return DateTimeOffset.UtcNow;
            }
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct PRINTER_INFO_2
    {
        public string? pServerName;
        public string? pPrinterName;
        public string? pShareName;
        public string? pPortName;
        public string? pDriverName;
        public string? pComment;
        public string? pLocation;
        public IntPtr pDevMode;
        public string? pSepFile;
        public string? pPrintProcessor;
        public string? pDatatype;
        public string? pParameters;
        public IntPtr pSecurityDescriptor;
        public uint Attributes;
        public uint Priority;
        public uint DefaultPriority;
        public uint StartTime;
        public uint UntilTime;
        public uint Status;
        public uint cJobs;
        public uint AveragePPM;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct JOB_INFO_1
    {
        public uint JobId;
        public string? pPrinterName;
        public string? pMachineName;
        public string? pUserName;
        public string? pDocument;
        public string? pDatatype;
        public string? pStatus;
        public uint Status;
        public uint Priority;
        public uint Position;
        public uint TotalPages;
        public uint PagesPrinted;
        public SYSTEMTIME Submitted;
    }

    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool OpenPrinter(string pPrinterName, out IntPtr phPrinter, ref PRINTER_DEFAULTS pDefault);

    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool OpenPrinter(string pPrinterName, out IntPtr phPrinter, IntPtr pDefault);

    [DllImport("winspool.drv", SetLastError = true)]
    private static extern bool ClosePrinter(IntPtr hPrinter);

    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool GetPrinter(IntPtr hPrinter, uint Level, IntPtr pPrinter, uint cbBuf, out uint pcbNeeded);

    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool EnumJobs(
        IntPtr hPrinter,
        uint FirstJob,
        uint NoJobs,
        uint Level,
        IntPtr pJob,
        uint cbBuf,
        out uint pcbNeeded,
        out uint pcReturned);

    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool SetJob(IntPtr hPrinter, uint JobId, uint Level, IntPtr pJob, uint Command);

    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool SetPrinter(IntPtr hPrinter, uint Level, IntPtr pPrinter, uint Command);

    public static SpoolerSnapshot ReadQueue(string printerName)
    {
        if (!OpenPrinter(printerName, out var handle, IntPtr.Zero) || handle == IntPtr.Zero)
            return new SpoolerSnapshot(false, false, []);

        try
        {
            var paused = ReadPrinterPaused(handle);
            var jobs = ReadJobs(handle);
            return new SpoolerSnapshot(true, paused, jobs);
        }
        finally
        {
            ClosePrinter(handle);
        }
    }

    public static string? CancelJob(string printerName, int jobId)
    {
        if (jobId <= 0) return null;
        var defaults = new PRINTER_DEFAULTS { DesiredAccess = PrinterAccessUse };
        if (!OpenPrinter(printerName, out var handle, ref defaults) || handle == IntPtr.Zero)
        {
            if (!OpenPrinter(printerName, out handle, IntPtr.Zero) || handle == IntPtr.Zero)
                return "无法打开本机打印队列。";
        }

        try
        {
            if (SetJob(handle, (uint)jobId, 0, IntPtr.Zero, JobControlCancel)
                || SetJob(handle, (uint)jobId, 0, IntPtr.Zero, JobControlDelete))
                return null;
            var err = Marshal.GetLastWin32Error();
            return err == 87 ? null : "未能取消该任务，可能已完成或已离开队列。";
        }
        finally
        {
            ClosePrinter(handle);
        }
    }

    public static string? ResumeQueue(string printerName)
    {
        var defaults = new PRINTER_DEFAULTS { DesiredAccess = PrinterAllAccess };
        if (!OpenPrinter(printerName, out var handle, ref defaults) || handle == IntPtr.Zero)
            return "请在 Windows 打印队列中继续任务。";
        try
        {
            return SetPrinter(handle, 0, IntPtr.Zero, PrinterControlResume)
                ? null
                : "未能自动恢复打印队列，请在系统打印队列中点击继续。";
        }
        finally
        {
            ClosePrinter(handle);
        }
    }

    private static bool ReadPrinterPaused(IntPtr handle)
    {
        GetPrinter(handle, 2, IntPtr.Zero, 0, out var needed);
        if (needed == 0 || needed > 256 * 1024) return false;
        var buffer = Marshal.AllocHGlobal((int)needed);
        try
        {
            if (!GetPrinter(handle, 2, buffer, needed, out _)) return false;
            var info = Marshal.PtrToStructure<PRINTER_INFO_2>(buffer);
            return (info.Status & PrinterStatusPaused) != 0;
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }
    }

    private static List<SpoolerJob> ReadJobs(IntPtr handle)
    {
        var result = new List<SpoolerJob>();
        EnumJobs(handle, 0, 64, 1, IntPtr.Zero, 0, out var needed, out _);
        if (needed == 0 || needed > 1024 * 1024) return result;
        var buffer = Marshal.AllocHGlobal((int)needed);
        try
        {
            if (!EnumJobs(handle, 0, 64, 1, buffer, needed, out _, out var returned) || returned == 0)
                return result;
            var stride = Marshal.SizeOf<JOB_INFO_1>();
            for (var i = 0; i < returned; i++)
            {
                var ptr = IntPtr.Add(buffer, i * stride);
                var info = Marshal.PtrToStructure<JOB_INFO_1>(ptr);
                var name = CleanJobName(info.pDocument);
                var state = MapJobState(info.Status);
                result.Add(new SpoolerJob((int)info.JobId, name, state, info.Submitted.ToUtcDateTimeOffset(), info.Status));
            }
            return result;
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }
    }

    private static string CleanJobName(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return "未命名文档";
        var cleaned = string.Join(' ', raw.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
        return cleaned.Length > 120 ? cleaned[..120] : cleaned;
    }

    private static int MapJobState(uint status)
    {
        if ((status & (JobStatusDeleting | JobStatusDeleted)) != 0) return 7;
        if ((status & (JobStatusError | JobStatusBlockedDevQ | JobStatusOffline | JobStatusPaperOut | JobStatusUserIntervention)) != 0) return 8;
        if ((status & (JobStatusPrinted | JobStatusComplete)) != 0 && (status & (JobStatusPrinting | JobStatusSpooling)) == 0) return 9;
        if ((status & JobStatusPaused) != 0) return 4;
        if ((status & (JobStatusPrinting | JobStatusSpooling)) != 0) return 5;
        return 3;
    }
}
