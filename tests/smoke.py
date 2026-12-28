"""Run the snapshot in mpv without a window, network requests or user media."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]

PROBE = """
local steps = {
    function()
        assert(not mp.get_property_bool('osc'), 'duplicate OSC')
        assert(mp.get_property_bool('save-position-on-quit'), 'resume disabled')
        assert(mp.get_property_native('user-data/native-hover/enabled') == false)
        mp.commandv('keypress', 'F1')
    end,
    function()
        assert(mp.get_property_native('user-data/uosc/menu/type') == 'menu')
        mp.commandv('script-message-to', 'uosc', 'close-menu')
    end,
    function()
        mp.commandv('keypress', 'F8')
    end,
    function()
        assert(mp.get_property_native('user-data/uosc/menu/type') == 'quick-help')
        mp.commandv('keypress', 'ESC')
    end,
    function()
        mp.set_property_number('speed', 1.25)
        mp.commandv('keydown', 'SPACE')
        return 0.7
    end,
    function()
        assert(mp.get_property_number('speed') == 2, 'hold speed')
        mp.commandv('keyup', 'SPACE')
    end,
    function()
        assert(mp.get_property_number('speed') == 1.25, 'restore speed')
        assert(mp.get_property_bool('pause'), 'hold toggled pause')
        mp.commandv('keypress', 'Ctrl+ш')
    end,
    function()
        assert(mp.get_property_native('user-data/native-hover/enabled'))
        assert(mp.get_property_native('user-data/native-hover/request_count') == 0)
        mp.commandv('keypress', 'Ctrl+i')
        mp.commandv('keypress', 'Ctrl+F6')
    end,
    function()
        assert(not mp.get_property_native('user-data/native-hover/enabled'))
        assert(mp.get_property_native('user-data/uosc/menu/type') == 'autosubsync')
        mp.msg.info('snapshot OK')
        mp.commandv('quit')
    end,
}
local function run(i)
    local ok, delay = pcall(steps[i])
    if not ok then
        mp.msg.error('step ' .. i .. ' failed: ' .. tostring(delay))
        mp.commandv('quit', '1')
    elseif steps[i+1] then
        mp.add_timeout(delay or 0.25, function() run(i+1) end)
    end
end
mp.register_event('file-loaded', function() mp.add_timeout(0.3, function() run(1) end) end)
"""


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("mpv", help="Path to mpv.exe")
    args = cli.parse_args()
    manifest = json.loads((ROOT / "managed-files.json").read_text(encoding="utf-8"))
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        config = work / "mpv"
        for name in manifest["snapshot_files"]:
            dest = config / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes((ROOT / name).read_bytes())
        probe, log = work / "probe.lua", work / "mpv.log"
        probe.write_text(PROBE, encoding="utf-8")
        run = subprocess.run([
            args.mpv, f"--config-dir={config}", f"--script={probe}", f"--log-file={log}",
            "--no-terminal", "--no-force-window", "--no-media-controls", "--vo=null",
            "--ao=null", "--pause", "--hwdec=no", f"--watch-later-dir={work}",
            "av://lavfi:color=s=640x360:d=30",
        ], timeout=12)
        output = log.read_text(encoding="utf-8", errors="replace")
        issues = [line for line in output.splitlines() if re.search(r"\]\[[wef]\]", line)]
        if run.returncode or issues or "[probe] snapshot OK" not in output:
            raise SystemExit("\n".join(issues) or output[-2000:])
        print("mpv smoke test passed")


if __name__ == "__main__":
    main()
