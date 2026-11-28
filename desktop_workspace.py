"""Project discovery and directory operations for the Articoder desktop fixture."""
import base64
from contextlib import ExitStack
import os
from pathlib import Path
import uuid


class DesktopWorkspace:
    def __init__(self, root, home):
        self.root = Path(root).resolve()
        self.home = Path(home).resolve()
        self.project_id = str(uuid.uuid5(uuid.NAMESPACE_URL, self.root.as_uri()))

    def project(self):
        stat = self.root.stat()
        return dict(id=self.project_id, name=self.root.name, roots=[{"path": str(self.root)}],
                    metadata={}, createdAt=int(stat.st_ctime), updatedAt=int(stat.st_mtime),
                    recencyAt=None)

    def path(self, name):
        if not isinstance(name, str) or not name:
            raise ValueError("Expected a directory path.")
        path = Path(name)
        if path.parts and path.parts[0] == "~":
            path = self.home.joinpath(*path.parts[1:])
        if not path.is_absolute() or ".." in path.parts:
            raise ValueError("Expected an absolute workspace path.")
        if Path("/tmp").is_symlink() and path.is_relative_to("/tmp"):
            path = Path("/tmp").resolve() / path.relative_to("/tmp")
        project_alias = self.home / self.root.name
        if path.is_relative_to(project_alias):
            return self.root / path.relative_to(project_alias)
        return path

    def path_probe(self, params):
        """Answer the two read-only path queries used by the desktop folder picker."""
        handle = params.get("processHandle")
        if not isinstance(handle, str) or not handle:
            raise ValueError("Expected a process handle.")
        command = params.get("command")
        if command == ["/bin/sh", "-c", 'printf "%s" "$HOME"']:
            output = str(self.home)
        elif command in (["pwd", "-P"], ["/bin/pwd", "-P"]):
            cwd = params.get("cwd")
            info = self.directory_request("fs/getMetadata", {"path": cwd})
            if not info["isDirectory"]:
                raise NotADirectoryError(cwd)
            output = str(self.path(cwd).resolve(strict=True)) + "\n"
        else:
            raise ValueError("The Articoder fixture supports only home and working-directory queries.")
        data = os.fsencode(output)
        cap = params.get("outputBytesCap")
        if cap is not None and (type(cap) is not int or cap < 0):
            raise ValueError("Expected a nonnegative output cap.")
        clipped = cap is not None and len(data) > cap
        data = data[:cap]
        streamed = bool(params.get("streamStdoutStderr") or params.get("tty"))
        events = []
        if streamed and (data or clipped):
            events.append(("process/outputDelta", dict(processHandle=handle, stream="stdout",
                          deltaBase64=base64.b64encode(data).decode("ascii"), capReached=clipped)))
        events.append(("process/exited", dict(processHandle=handle, exitCode=0, stderr="",
                      stdout="" if streamed else os.fsdecode(data), stdoutCapReached=clipped,
                      stderrCapReached=False, outputDrainTimedOut=False)))
        return events

    def directory_request(self, method, params, *, writable=True):
        path = self.path(params.get("path"))
        roots = (self.root, self.home)
        base = next((root for root in roots if path.is_relative_to(root)), None)
        # Above the project, the picker only needs the next directory on the route to it.
        children = []
        if path in self.root.parents:
            children = [path / self.root.relative_to(path).parts[0]]
        if base is None and not children:
            raise PermissionError(f"Outside the Articoder workspace: {path}")
        parts = path.relative_to(base).parts if base else ()
        if base == self.root and any(part.startswith(".") for part in parts):
            raise PermissionError(f"Private project path: {path}")

        if method == "fs/createDirectory":
            # Desktop provisions its conversation folder before the new thread exists.
            chat_root = self.home / "Documents" / "Codex"
            if not writable and not (base == self.home and path.is_relative_to(chat_root)):
                raise PermissionError("This chat has explicit read-only access.")
            recursive = params.get("recursive")
            if recursive is None:
                recursive = True
            if not isinstance(recursive, bool):
                raise ValueError("recursive must be a boolean.")
            if base is None:
                if recursive and path.is_dir():
                    return {}
                raise PermissionError(f"Directory creation is limited to the Articoder workspace: {path}")
            # Anchor each operation to the opened parent, even if a link changes concurrently.
            flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
            with ExitStack() as files:
                parent = os.open(base, flags)
                files.callback(os.close, parent)
                for index, part in enumerate(parts):
                    if recursive or index == len(parts) - 1:
                        try:
                            os.mkdir(part, mode=0o700, dir_fd=parent)
                        except FileExistsError:
                            if not recursive:
                                raise
                    parent = os.open(part, flags, dir_fd=parent)
                    files.callback(os.close, parent)
                if not parts and not recursive:
                    raise FileExistsError(str(path))
            return {}

        if base and not path.resolve().is_relative_to(base):
            raise PermissionError(f"Link points outside the Articoder workspace: {path}")
        if method == "fs/getMetadata":
            stat = path.stat()
            return dict(isDirectory=path.is_dir(), isFile=path.is_file(), isSymlink=path.is_symlink(),
                        createdAtMs=int(getattr(stat, "st_birthtime", 0) * 1000),
                        modifiedAtMs=stat.st_mtime_ns // 1_000_000)
        if base:
            children = (entry for entry in path.iterdir()
                        if not entry.name.startswith(".") and not entry.is_symlink())
        entries = [dict(fileName=entry.name, isDirectory=entry.is_dir(), isFile=entry.is_file())
                   for entry in sorted(children)]
        if path == self.home:
            entries.append(dict(fileName=self.root.name, isDirectory=True, isFile=False))
        return {"entries": entries}
