from pathlib import Path
import argparse
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoHeaderNode.swift"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--source-only", action="store_true")
    args = parser.parse_args()
    source = SOURCE.read_text(encoding="utf-8")
    start = source.index("\n", source.index("let apparentBackgroundHeight =")) + 1
    end = source.index("\n        if displayStandardTitle {", start)
    layout = source[start:end]
    wallet_height = source.index("let balanceBottom =")
    wallet_start = source.rindex("\n        if ", 0, wallet_height) + 1
    wallet_end = source.index("\n        let rawHeight: CGFloat", wallet_height)
    fixture = Path(__file__).with_name("fixtures.swift").read_text(encoding="utf-8")
    fixture = fixture.replace("        fatalError(\"production layout\")", layout)
    fixture = fixture.replace("        // Production wallet height", source[wallet_start:wallet_end].rstrip())
    if args.source_only:
        print("profile header layout integration checks passed; Swift behavior was not executed")
        return
    compiler = shutil.which("swiftc")
    if compiler is None:
        raise SystemExit("swiftc is required; run on macOS with Xcode.")
    with tempfile.TemporaryDirectory(prefix="profile-header-layout-") as directory:
        directory = Path(directory)
        main_file = directory / "main.swift"
        executable = directory / "layout-tests"
        main_file.write_text(fixture, encoding="utf-8")
        subprocess.run([compiler, str(main_file), "-o", str(executable)], check=True)
        subprocess.run([str(executable)], check=True)
        subprocess.run([compiler, "-frontend", "-parse", str(SOURCE)], check=True)


if __name__ == "__main__":
    main()
