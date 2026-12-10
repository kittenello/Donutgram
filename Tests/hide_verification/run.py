"""Compile actual display getters, settings and badge lookup against small peer fixtures."""
from pathlib import Path
import argparse
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
CORE = ROOT / "submodules/TelegramCore/Sources"


def block(source, marker):
    start = source.index(marker)
    start = source.rfind("\n", 0, start) + 1
    opening = source.index("{", start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


def harness():
    utils = (CORE / "Utils/PeerUtils.swift").read_text(encoding="utf-8")
    engine = (CORE / "TelegramEngine/Peers/Peer.swift").read_text(encoding="utf-8")
    properties = ["isVerified", "verificationIconFileId", "donutgramDisplayIsVerified", "donutgramDisplayVerificationIconFileId"]
    peer_getters = "\n".join(block(utils, f"var {name}:") for name in properties)
    engine_getters = "\n".join(block(engine, f"var {name}:") for name in properties)
    verification = block((CORE / "SyncCore/SyncCore_TelegramUser.swift").read_text(encoding="utf-8"), "public struct PeerVerification:")
    policy = (CORE / "Donutgram/DonutgramVerificationDisplay.swift").read_text(encoding="utf-8")
    badge = (ROOT / "submodules/TelegramUI/Components/ChatTitleView/Sources/DonutgramTeamBadge.swift").read_text(encoding="utf-8")
    badge_start = badge.index("public enum DonutgramBadge:")
    badge_end = badge.index("/// `.compact`")
    profile_sources = ROOT / "submodules/TelegramUI/Components/PeerInfo/ProfileScreen/Sources"
    profile_marks = (profile_sources / "ProfileHeaderVerificationMarks.swift").read_text(encoding="utf-8")
    production = "\n".join([
        verification, policy,
        "public extension Peer {\n" + peer_getters + "\n}",
        "public extension EnginePeer {\n" + engine_getters + "\n}",
        badge[badge_start:badge_end], block(profile_marks, "struct ProfileHeaderVerificationMarks"),
    ])
    template = Path(__file__).with_name("fixtures.swift").read_text(encoding="utf-8")
    assert template.count("// PRODUCTION") == 1

    # Any raw UI access must be an explicit trust/action/model-copy exception.
    exceptions = {
        "submodules/TelegramUI/Sources/ChatController.swift",
        "submodules/TelegramUI/Sources/Chat/ChatControllerOpenWebApp.swift",
        "submodules/TelegramUI/Sources/ChatControllerOpenAttachmentMenu.swift",
        "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoScreen.swift",
        "submodules/TelegramCallsUI/Sources/PresentationGroupCall.swift",
        "submodules/JoinLinkPreviewUI/Sources/JoinLinkPreviewController.swift",
        "submodules/JoinLinkPreviewUI/Sources/JoinLinkPreviewPeerContentNode.swift",
        "submodules/WebUI/Sources/WebAppTitleView.swift",
        "submodules/WebUI/Sources/FullscreenControlsComponent.swift",
        "submodules/ImportStickerPackUI/Sources/ImportStickerPackController.swift",
        "submodules/TelegramUI/Components/Chat/ChatMessageForwardInfoNode/Sources/ChatMessageForwardInfoNode.swift",
        "submodules/TelegramUI/Components/Chat/ChatMessageItemCommon/Sources/ChatMessageForwardInfoBadges.swift",
        "submodules/TelegramUI/Components/PeerInfo/ProfileScreen/Sources/Settings/SettingsRowActions.swift",
        "submodules/ImportStickerPackUI/Sources/StickerPackPreviewGridItem.swift",
    }
    # Raw peer `.verificationIconFileId` reads allowed only for model copies or bot-verification admin actions.
    icon_exceptions = {
        "submodules/TelegramUI/Components/Chat/ChatRecentActionsController/Sources/ChatRecentActionsHistoryTransition.swift",
        "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoScreen.swift",
        "submodules/TelegramUI/Components/PeerInfo/ProfileScreen/Sources/Actions/ProfileBotEditHandler.swift",
        "submodules/TelegramUI/Components/RankChatPreviewItem/Sources/RankChatPreviewItem.swift",
    }
    # Already-filtered view-model / struct properties named `verificationIconFileId` (never raw peer reads).
    icon_model_files = {
        "submodules/TelegramUI/Components/Chat/ChatMessageForwardInfoNode/Sources/ChatMessageForwardInfoNode.swift",
        "submodules/TelegramUI/Components/Chat/ChatMessageItemCommon/Sources/ChatMessageForwardInfoBadges.swift",
        "submodules/TelegramUI/Components/PeerInfo/ProfileModel/Sources/ProfileContent.swift",
        "submodules/TelegramUI/Components/PeerInfo/ProfileScreen/Sources/ProfileChannelSnapshotAdapter.swift",
        "submodules/TelegramUI/Components/PeerInfo/ProfileScreen/Sources/ProfileGroupSnapshotAdapter.swift",
        "submodules/TelegramUI/Components/PeerInfo/ProfileScreen/Sources/PageCore/ProfilePageCore+Layout.swift",
        "submodules/TelegramUI/Components/PeerInfo/ProfileScreen/Sources/ProfileSavedMessagesSnapshotAdapter.swift",
        "submodules/TelegramUI/Components/PeerInfo/ProfileScreen/Sources/ProfileSnapshotAdapter.swift",
        "submodules/WebUI/Sources/FullscreenControlsComponent.swift",
        "submodules/WebUI/Sources/WebAppController.swift",
        "submodules/WebUI/Sources/WebAppTitleView.swift",
    }
    icon_model_receivers = {"self", "lhs", "rhs", "content", "badges", "snapshot", "component", "title"}
    icon_access_re = re.compile(r"(\w+)\??\.verificationIconFileId\b")
    for file in (ROOT / "submodules").rglob("*.swift"):
        relative = file.relative_to(ROOT).as_posix()
        if relative.startswith(("submodules/TelegramCore/", "submodules/TelegramApi/")) or "/Tests/" in relative:
            continue
        source = file.read_text(encoding="utf-8")
        if ".isVerified" in source:
            assert relative in exceptions, f"Unfiltered UI verification: {relative}"
        for match in icon_access_re.finditer(source):
            receiver = match.group(1)
            if relative in icon_exceptions:
                continue
            if relative in icon_model_files and receiver in icon_model_receivers:
                continue
            raise AssertionError(f"Unfiltered third-party icon ({receiver}.verificationIconFileId): {relative}")

    profile = (ROOT / "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoProfileItems.swift").read_text(encoding="utf-8")
    assert profile.count("DonutgramVerificationDisplay.verification((data.cachedData as?") == 2
    profile_v2 = (ROOT / "submodules/TelegramUI/Components/PeerInfo/ProfileScreen/Sources/ProfileScreenComponent.swift").read_text(encoding="utf-8")
    assert profile_v2.count("DonutgramVerificationDisplay.verification(cachedData.verification)") == 2
    for name in ["ProfileSnapshotAdapter.swift", "ProfileChannelSnapshotAdapter.swift", "ProfileGroupSnapshotAdapter.swift"]:
        adapter = (ROOT / "submodules/TelegramUI/Components/PeerInfo/ProfileScreen/Sources" / name).read_text(encoding="utf-8")
        assert "DonutgramVerificationDisplay.verification(" in adapter, f"Missing verification filter in {name}"
    for name in ["WebAppTitleView.swift", "FullscreenControlsComponent.swift"]:
        web_view = (ROOT / "submodules/WebUI/Sources" / name).read_text(encoding="utf-8")
        assert "DonutgramVerificationDisplay.iconFileId(" in web_view, f"Missing iconFileId filter in {name}"
    panels = (ROOT / "submodules/TelegramUI/Sources/ChatInterfaceTitlePanelNodes.swift").read_text(encoding="utf-8")
    assert "if !DonutgramVerificationDisplay.isHidden, let _ = chatPresentationInterfaceState.peerVerification" in panels
    card = (ROOT / "submodules/TelegramUI/Components/Chat/ChatUserInfoItem/Sources/ChatUserInfoItem.swift").read_text(encoding="utf-8")
    assert "DonutgramVerificationDisplay.verification(item.verification)" in card
    appearance = (ROOT / "Donutgram/DGSettingsUI/Sources/DGFeatureControllers.swift").read_text(encoding="utf-8")
    assert '"hideVerification", "Скрыть верификацию", s.hideVerification' in appearance, "Settings entry is missing"
    assert 'case "hideVerification": s.hideVerification = value' in appearance, "Settings entry is not wired to the flag"
    assert "hideVerification" not in badge
    profile_header = (profile_sources / "ProfileHeaderView.swift").read_text(encoding="utf-8")
    profile_layout = (profile_sources / "PageCore/ProfilePageCore+Layout.swift").read_text(encoding="utf-8")
    assert "donutgramBadgeContent(teamBadge, sizeType: .large)" in profile_header
    assert "presentDonutgramBadge(teamBadge, context: context, peerName: peerName)" in profile_header
    assert "verification: verification, nameLines: nameLines" in profile_layout
    assert "ProfileHeaderVerificationMarks(peerId: peer.id" in (profile_sources / "ProfileScreenInitialData.swift").read_text(encoding="utf-8")
    for name in ["ChatTitleComponent.swift", "ChatTitleView.swift"]:
        source = (ROOT / "submodules/TelegramUI/Components/ChatTitleView/Sources" / name).read_text(encoding="utf-8")
        assert "donutgramBadge(peerId: peer.id)" in source
        assert "donutgramBadgeContent(" in source
    source = (ROOT / "submodules/ChatListUI/Sources/Node/ChatListItem.swift").read_text(encoding="utf-8")
    assert source.count("if let badge = donutgramBadge(peerId: peer.id)") == 2
    return template.replace("// PRODUCTION", production)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--source-only", action="store_true")
    args = parser.parse_args()
    source = harness()
    if args.source_only:
        print("Verification getter extraction, UI coverage and Donutgram badge source checks passed; Swift execution was not run.")
        return
    swift = shutil.which("swiftc")
    if not swift:
        raise SystemExit("swiftc is required; run on macOS with Xcode.")
    with tempfile.TemporaryDirectory(prefix="donutgram-verification-") as temporary:
        directory = Path(temporary)
        settings = list((ROOT / "Donutgram/DGSimpleSettings/Sources").glob("*.swift"))
        subprocess.run([swift, "-warnings-as-errors", "-emit-library", "-emit-module", "-module-name", "DGSimpleSettings",
                        *map(str, settings), "-o", str(directory / "libDGSimpleSettings.dylib")], cwd=directory, check=True)
        main_file = directory / "main.swift"
        executable = directory / "verification-tests"
        main_file.write_text(source, encoding="utf-8")
        subprocess.run([swift, "-warnings-as-errors", str(main_file), "-I", str(directory), "-L", str(directory),
                        "-lDGSimpleSettings", "-Xlinker", "-rpath", "-Xlinker", str(directory), "-o", str(executable)], check=True)
        subprocess.run([str(executable)], check=True)
        subprocess.run([str(executable), "write-setting"], check=True)
        subprocess.run([str(executable), "read-setting"], check=True)
        subprocess.run([str(executable), "read-restored"], check=True)
        # Parse every changed Swift file, including complete UI files.
        changed = subprocess.check_output(["git", "diff", "--name-only", "--diff-filter=d", "HEAD^1", "HEAD"], cwd=ROOT, text=True).splitlines()
        for file in changed:
            if file.endswith(".swift"):
                subprocess.run([swift, "-frontend", "-parse", "-enable-bare-slash-regex", str(ROOT / file)], check=True)
        print("Changed Swift source parsing passed.")


if __name__ == "__main__":
    main()
