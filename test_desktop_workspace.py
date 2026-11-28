"""Desktop opens a projectless chat by creating, inspecting, then resolving its folder."""
import base64
from pathlib import Path
import tempfile
import unittest

from desktop_workspace import DesktopWorkspace


class DesktopWorkspaceTest(unittest.TestCase):
    def test_projectless_folder_and_project_picker(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve() / "progp"
            root.mkdir()
            home = root.parent / "home"
            home.mkdir()
            workspace = DesktopWorkspace(root, home)
            folder = home / "Documents" / "Codex"
            for _ in range(2):
                self.assertEqual(workspace.directory_request("fs/createDirectory", {"path": str(folder)}), {})
            self.assertTrue(workspace.directory_request("fs/getMetadata", {"path": str(folder)})["isDirectory"])
            entries = workspace.directory_request("fs/readDirectory", {"path": "~"})["entries"]
            self.assertIn({"fileName": "progp", "isDirectory": True, "isFile": False}, entries)
            for cwd, expected in ((folder, folder), (home / "progp", root)):
                delta, exited = workspace.path_probe(dict(processHandle="p", command=["pwd", "-P"],
                                                         cwd=str(cwd), streamStdoutStderr=True))
                self.assertEqual(delta[0], "process/outputDelta")
                self.assertEqual(base64.b64decode(delta[1]["deltaBase64"]).decode(), str(expected) + "\n")
                self.assertEqual(exited[0], "process/exited")
                self.assertEqual(exited[1]["stdout"], "")
                self.assertEqual(exited[1]["exitCode"], 0)

    def test_read_only_conversation_setup_is_scoped_to_chat_storage(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp).resolve()
            workspace = DesktopWorkspace(base / "repo", base / "home")
            workspace.root.mkdir()
            workspace.home.mkdir()
            folder = workspace.home / "Documents" / "Codex" / "day" / "chat"
            def create(path):
                return workspace.directory_request("fs/createDirectory", {"path": str(path)}, writable=False)

            for path in [folder, folder / "work", folder / "outputs", folder]:
                self.assertEqual(create(path), {})
            (folder / "link").symlink_to(workspace.root, target_is_directory=True)
            for path in [workspace.root / "edit", workspace.home / "repo" / "edit",
                         workspace.home / "mail", folder / "link" / "edit"]:
                with self.subTest(path=path), self.assertRaises(OSError):
                    create(path)
                self.assertFalse(path.exists())

    def test_workspace_creation_respects_boundaries(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp).resolve()
            workspace = DesktopWorkspace(base / "repo", base / "home")
            workspace.root.mkdir()
            workspace.home.mkdir()
            (workspace.root / "link").symlink_to(base, target_is_directory=True)
            for target in (base / "new", workspace.root / "link" / "new", workspace.root / ".git" / "new"):
                with self.assertRaises(OSError):
                    workspace.directory_request("fs/createDirectory", {"path": str(target)})
                self.assertFalse(target.exists())
