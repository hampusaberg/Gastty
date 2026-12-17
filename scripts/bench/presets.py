"""Bundle-specific setup. Unknown apps need only an executable and a zsh."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PRESETS = {
    "gastty": ROOT / "build/Build/Products/Release/Gastty.app",
    "ghostty": Path("/Applications/Ghostty.app"),
    "iterm2": next((p for p in (Path("/Applications/iTerm.app"), Path("/Applications/iTerm2.app"))
                    if p.is_dir()), Path("/Applications/iTerm.app")),
    "terminal": Path("/System/Applications/Utilities/Terminal.app"),
    "warp": Path("/Applications/Warp.app"),
    "cmux": Path("/Applications/cmux.app"),
    "wave": Path("/Applications/Wave.app"),
}

SINGLE_INSTANCE = {"com.cmuxterm.app"}


def prepare(bundle, home):
    # Side-by-side Gastty builds may use suffixed IDs such as com.hampusaberg.Gastty.base.
    gastty = bundle == "com.hampusaberg.Gastty" or bundle.startswith("com.hampusaberg.Gastty.")
    if gastty or bundle == "com.mitchellh.ghostty":
        config = home / ".config/ghostty"
        config.mkdir(parents=True)
        (config / "config").write_text("window-width = 111\nwindow-height = 31\n")
    if gastty:
        support = home / "Library/Application Support" / bundle
        support.mkdir(parents=True)
        (support / "settings.json").write_text('{"hasCompletedOnboarding":true}')
    if bundle == "dev.commandline.waveterm":
        return ["--user-data-dir=" + str(home / "electron")]
    return []
