#!/usr/bin/env python3
"""Idempotently tune the HP DeskJet 4900 hpcups PPD for optimal quality, speed, and ink usage.

Enhancements applied to drv:///hpcups.drv/hp-deskjet_4900_series.ppd:
1. Prioritize KGray (pure black cartridge) before CMYGray while keeping RGB (Color) as default,
   so IPP print-color-mode=monochrome never wastes tri-color CMY ink.
2. Add standard *cupsPrintQuality (Draft=300dpi FastDraft, Normal=600dpi crisp default,
   High=1200x1200dpi printhead physical limit) so macOS/Windows/iOS Cmd+P maps print-quality
   directly to the optimal hpcups OutputType and HWResolution.
3. Add *APPrinterPreset entries for clean IPP preset mapping across Draft, Normal, Color, and Photo.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

MARKER = "*% hp-printer-tuned: v1"

CUPS_PRINT_QUALITY_BLOCK = """*% hp-printer-tuned: v1
*OpenUI *cupsPrintQuality/Quality Preset: PickOne
*OrderDependency: 15 AnySetup *cupsPrintQuality
*DefaultcupsPrintQuality: Normal
*cupsPrintQuality Draft/Draft (300 dpi Fast): "<</OutputType(-2)/HWResolution[300 300]>>setpagedevice"
*cupsPrintQuality Normal/Normal (600 dpi): "<</OutputType(0)/HWResolution[600 600]>>setpagedevice"
*cupsPrintQuality High/Best (1200 dpi Photo): "<</OutputType(2)/HWResolution[1200 1200]>>setpagedevice"
*CloseUI: *cupsPrintQuality
*APPrinterPreset Gray_with_Paper_Auto-Detect_-_Draft/Black and White - Draft: "
  *ColorModel KGray
  *cupsPrintQuality Draft
  *MediaType Plain
  com.apple.print.preset.graphicsType General
  com.apple.print.preset.quality low
"
*End
*APPrinterPreset Gray_with_Paper_Auto-Detect/Black and White: "
  *ColorModel KGray
  *cupsPrintQuality Normal
  *MediaType Plain
  com.apple.print.preset.graphicsType General
  com.apple.print.preset.quality mid
"
*End
*APPrinterPreset Color_with_Paper_Auto-Detect/Color: "
  *ColorModel RGB
  *cupsPrintQuality Normal
  *MediaType Plain
  com.apple.print.preset.graphicsType General
  com.apple.print.preset.quality mid
"
*End
*APPrinterPreset Photo_with_Paper_Auto-Detect/Color - High Resolution: "
  *ColorModel RGB
  *cupsPrintQuality High
  *MediaType Plain
  com.apple.print.preset.graphicsType Photo
  com.apple.print.preset.quality high
"
*End
"""

CMY_LINE = '*ColorModel CMYGray/High Quality Grayscale: "<</cupsColorSpace 1/cupsBitsPerColor 8/cupsRowStep 1>>setpagedevice"'
K_LINE = '*ColorModel KGray/Black Only Grayscale: "<</cupsColorSpace 1/cupsBitsPerColor 8/cupsRowStep 2>>setpagedevice"'


def tune_ppd_text(text: str) -> str:
    """Return tuned PPD text; idempotent when applied multiple times."""
    lines = text.splitlines()

    # 1. Ensure KGray appears before CMYGray so IPP monochrome picks pure black ink.
    try:
        cmy_idx = lines.index(CMY_LINE)
        k_idx = lines.index(K_LINE)
    except ValueError:
        cmy_idx = k_idx = -1
    if 0 <= cmy_idx < k_idx:
        lines[cmy_idx], lines[k_idx] = lines[k_idx], lines[cmy_idx]

    # 2. Keep Color (RGB) as the default color model.
    lines = [
        "*DefaultColorModel: RGB" if line.startswith("*DefaultColorModel:") else line
        for line in lines
    ]

    result = "\n".join(lines) + ("\n" if text.endswith("\n") else "")

    # 3. Insert *cupsPrintQuality and *APPrinterPreset block once right after *CloseUI: *OutputMode.
    if MARKER not in result and "*OpenUI *cupsPrintQuality" not in result:
        anchor = "*CloseUI: *OutputMode\n"
        if anchor not in result:
            raise ValueError("Expected '*CloseUI: *OutputMode' in hpcups PPD")
        result = result.replace(anchor, anchor + CUPS_PRINT_QUALITY_BLOCK, 1)

    return result


def tune_ppd_file(path: Path, *, validate: bool = True) -> bool:
    """Tune PPD in place with cupstestppd validation. Returns True if modified."""
    original = path.read_text(encoding="latin-1")
    tuned = tune_ppd_text(original)
    if tuned == original:
        return False

    tmp_fd, tmp_name = tempfile.mkstemp(prefix=".tune-ppd-", suffix=".ppd", dir=str(path.parent))
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(tmp_fd, "w", encoding="latin-1") as handle:
            handle.write(tuned)
        if validate and shutil.which("cupstestppd"):
            proc = subprocess.run(
                ["cupstestppd", "-q", str(tmp_path)],
                capture_output=True,
                text=True,
                check=False,
            )
            if proc.returncode != 0:
                detail = (proc.stderr or proc.stdout).strip()
                raise RuntimeError(f"cupstestppd rejected tuned PPD: {detail}")
        stat = path.stat()
        os.chmod(tmp_path, stat.st_mode & 0o7777)
        try:
            os.chown(tmp_path, stat.st_uid, stat.st_gid)
        except PermissionError:
            pass
        os.replace(tmp_path, path)
    except Exception:
        tmp_path.unlink(missing_ok=True)
        raise
    return True


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print(f"Usage: {argv[0]} /etc/cups/ppd/<queue>.ppd", file=sys.stderr)
        return 2
    ppd_path = Path(argv[1])
    if not ppd_path.is_file():
        print(f"PPD not found: {ppd_path}", file=sys.stderr)
        return 1
    changed = tune_ppd_file(ppd_path)
    print("updated" if changed else "unchanged")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
