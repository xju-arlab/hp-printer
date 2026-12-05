import importlib.util
from pathlib import Path

MODULE_PATH = Path(__file__).resolve().parent.parent / "scripts" / "auto-align-cartridge.py"
SPEC = importlib.util.spec_from_file_location("auto_align_cartridge", MODULE_PATH)
assert SPEC and SPEC.loader
auto_align = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(auto_align)


def _assessment(k_id="k-old", cmy_id="cmy-old"):
    states = {}
    if k_id is not None:
        states["K"] = {"consumableUniqueId": k_id}
    if cmy_id is not None:
        states["CMY"] = {"consumableUniqueId": cmy_id}
    return {"supplyStates": states}


def test_auto_align_baseline_settle_dual_swap_and_single_trigger():
    patches = []
    current = {"k": "k-1", "cmy": "cmy-1", "alerts": [], "calib_state": "idle", "last_result": "success"}

    def fake_cdm(method, path, body):
        if method == "GET" and path == "/cdm/supply/v1/supplyAssessment":
            return _assessment(current["k"], current["cmy"])
        if method == "GET" and path == "/cdm/calibration/v1/calibration/penAlignSemiauto":
            return {"state": current["calib_state"], "lastResult": current["last_result"]}
        if method == "GET" and path == "/cdm/print/v2/setupStatus":
            return {"carriageStatus": "ok"}
        if method == "GET" and path == "/cdm/supply/v1/cartridgeSetup":
            return {"state": "idle"}
        if method == "GET" and path == "/cdm/alert/v1/alerts":
            return {"alerts": current["alerts"]}
        if method == "PATCH" and path == "/cdm/calibration/v1/calibration/penAlignSemiauto":
            patches.append(body)
            return {}
        raise AssertionError(f"Unexpected CDM call: {method} {path}")

    # 1. Baseline initialized without triggering calibration.
    action, state = auto_align.evaluate_and_align(fake_cdm, {}, now=1000, queue_idle=True)
    assert action == "baseline_recorded"
    assert patches == []

    # 2. Same cartridges stay idle.
    action, state = auto_align.evaluate_and_align(fake_cdm, state, now=1120, queue_idle=True)
    assert action == "unchanged"
    assert patches == []

    # 3. Black removed mid-swap -> ignored safely.
    current["k"] = None
    action, state = auto_align.evaluate_and_align(fake_cdm, state, now=1200, queue_idle=True)
    assert action == "incomplete_cartridges"
    assert patches == []

    # 4. New Black installed -> enters pending_settle.
    current["k"] = "k-2"
    action, state = auto_align.evaluate_and_align(fake_cdm, state, now=1220, queue_idle=True)
    assert action == "pending_settle"
    assert patches == []

    # 5. New Color also installed 30s later -> resets pending_settle for combined pair.
    current["cmy"] = "cmy-2"
    action, state = auto_align.evaluate_and_align(fake_cdm, state, now=1250, queue_idle=True)
    assert action == "pending_settle"
    assert patches == []

    # 6. Within 90s settle window -> waits.
    action, state = auto_align.evaluate_and_align(fake_cdm, state, now=1300, queue_idle=True)
    assert action == "waiting_settle"
    assert patches == []

    # 7. Past settle window, but queue busy printing -> deferred.
    action, state = auto_align.evaluate_and_align(fake_cdm, state, now=1360, queue_idle=False)
    assert action == "deferred_busy_queue"
    assert patches == []

    # 8. Out of paper -> deferred until paper loaded.
    current["alerts"] = [{"category": "outOfMedia"}]
    action, state = auto_align.evaluate_and_align(fake_cdm, state, now=1400, queue_idle=True)
    assert action == "deferred_printer_alert"
    assert patches == []

    # 9. Paper loaded and idle -> triggers penAlignSemiauto once!
    current["alerts"] = []
    action, state = auto_align.evaluate_and_align(fake_cdm, state, now=1420, queue_idle=True)
    assert action == "alignment_triggered"
    assert patches == [{"state": "pending"}]

    # 10. Subsequent ticks never re-trigger for the same cartridge pair.
    action, state = auto_align.evaluate_and_align(fake_cdm, state, now=1600, queue_idle=True)
    assert action == "unchanged"
    assert len(patches) == 1


def test_auto_align_skips_duplicate_when_printer_self_aligns():
    patches = []
    calib_state = {"state": "processing", "lastResult": "success"}

    def fake_cdm(method, path, body):
        if method == "GET" and path == "/cdm/supply/v1/supplyAssessment":
            return _assessment("k-new", "cmy-new")
        if method == "GET" and path == "/cdm/calibration/v1/calibration/penAlignSemiauto":
            return dict(calib_state)
        if method == "PATCH":
            patches.append(body)
            return {}
        return {}

    state = {"aligned_fingerprint": "old-fp", "aligned_at": 100, "pending_fingerprint": auto_align.cartridge_fingerprint(_assessment("k-new", "cmy-new")), "pending_since": 200}
    action, state = auto_align.evaluate_and_align(fake_cdm, state, now=320, queue_idle=True)
    assert action == "printer_already_aligning"
    assert state["printer_self_aligning"] is True

    calib_state["state"] = "idle"
    action, state = auto_align.evaluate_and_align(fake_cdm, state, now=440, queue_idle=True)
    assert action == "printer_self_aligned"
    assert patches == []
