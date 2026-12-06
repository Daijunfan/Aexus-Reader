#!/usr/bin/env python3
"""Stage and atomically install the two signed MarginReader executables on macOS."""
import ctypes
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
from contextlib import contextmanager

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parent.parent


def sources():
    paths = [ROOT / "Package.swift"]
    paths += sorted(p for p in (ROOT / "Sources").rglob("*") if p.is_file())
    paths += sorted(
        p for p in (ROOT / "Scripts").iterdir()
        if p.is_file() and p.suffix in (".py", ".swift", ".sh", ".icns", ".json")
    )
    h = hashlib.sha256()
    for path in paths:
        h.update(str(path.relative_to(ROOT)).encode())
        h.update(path.read_bytes())
    return h.hexdigest()

NAME = "Reader.app"
LEGACY_NAMES = ("Aexus MarginReader.app",)
IDENTIFIER = "com.aexus.marginreader"
MAIN = Path("Contents/MacOS/AexusMarginReader")
XMIND = Path("Contents/MacOS/aexus-xmind")
CLI = Path("Contents/Resources/bin/aexus-margin")
XMIND_CLI = Path("Contents/Resources/bin/aexus-xmind")
PLIST = Path("Contents/Info.plist")
MANIFEST = Path("Contents/Resources/BuildManifest.json")
LSREGISTER = Path("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as file:
        for block in iter(lambda: file.read(1024 * 1024), b""):
            result.update(block)
    return result.hexdigest()


def atomic_json(path, value):
    with tempfile.NamedTemporaryFile(dir=path.parent, mode="w", delete=False) as file:
        temp = Path(file.name)
        try:
            json.dump(value, file, indent=2)
            file.write("\n")
            file.flush()
            os.fsync(file.fileno())
            os.replace(temp, path)
        finally:
            if temp.exists():
                temp.unlink()


@contextmanager
def lock_directory(folder):
    fd = os.open(folder, os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    finally:
        os.close(fd)


def rename(src, dst, swap):
    # SWAP keeps the old bundle reachable throughout verification. EXCL protects a first installation.
    fn = ctypes.CDLL(None, use_errno=True).renamex_np
    fn.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    fn.restype = ctypes.c_int
    if fn(os.fsencode(src), os.fsencode(dst), 2 if swap else 4):
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code), str(dst))


def owned_info(bundle):
    require(bundle.is_dir() and not bundle.is_symlink(), f"Expected a real app bundle at {bundle}")
    info = plistlib.loads((bundle / PLIST).read_bytes())
    require(info.get("CFBundleIdentifier") == IDENTIFIER and info.get("CFBundleExecutable") == MAIN.name,
            f"An unrelated bundle occupies {bundle}")
    return info


def version(binary, xmind=False):
    with tempfile.TemporaryDirectory(prefix="aexus-check-version-") as folder:
        env = dict(os.environ, AEXUS_HEADLESS_TEST="1", AEXUS_MARGIN_CLI="1",
                   AEXUS_MARGIN_DB=folder + "/decoy.sqlite", AEXUS_MARGIN_SOCK=folder + "/no.sock",
                   AEXUS_XMIND_SOCKET=folder + "/no-xmind.sock")
        args = ["--version"] if xmind else ["--cli", "--version", "--json"]
        value = subprocess.check_output([str(binary), *args], env=env, text=True, timeout=15, stderr=subprocess.PIPE).strip()
        require(not Path(env["AEXUS_MARGIN_DB"]).exists(), "The version check opened a database")
    if xmind:
        require(value.startswith("Aexus Xmind CLI "), f"Unexpected Xmind version from {binary}")
        return value
    data = json.loads(value)
    require(data.get("name") == "aexus-margin" and re.fullmatch(r"\d+\.\d+\.\d+", data.get("version", "")),
            f"Unexpected MarginReader version from {binary}")
    return data["version"]


def write_manifest(bundle, release_binary, before):
    require(sources() == before, "Production sources changed during the release build")
    info = owned_info(bundle)
    record = dict(version=version(release_binary), build=info["CFBundleVersion"],
                  builtAt=datetime.datetime.now().astimezone().isoformat(), sourceSHA256=before,
                  baseCommit=subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
                  preSignBinarySHA256=digest(bundle / MAIN), iconSHA256=digest(bundle / "Contents/Resources/AppIcon.icns"))
    atomic_json(bundle / MANIFEST, record)
    info.update(CFBundleShortVersionString=record["version"], AexusBuildTimestamp=record["builtAt"], AexusSourceSHA256=before)
    (bundle / PLIST).write_bytes(plistlib.dumps(info, sort_keys=False))


def signed_identity(bundle, source_hash):
    info = owned_info(bundle)
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "-R=identifier \"" + IDENTIFIER + "\"", bundle], check=True)
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", bundle / XMIND], check=True)
    for path in (MAIN, XMIND, PLIST, MANIFEST):
        require((bundle / path).resolve() == bundle / path and (bundle / path).is_file(), f"Invalid bundled path {path}")
    require((bundle / CLI).is_symlink() and (bundle / CLI).resolve() == bundle / MAIN, "Invalid bundled CLI alias")
    require((bundle / XMIND_CLI).is_symlink() and (bundle / XMIND_CLI).resolve() == bundle / XMIND, "Invalid bundled Xmind CLI alias")
    manifest = json.loads((bundle / MANIFEST).read_text())
    require(manifest["sourceSHA256"] == info.get("AexusSourceSHA256") == source_hash, "Stage and checkout source identities differ")
    require(manifest["version"] == info.get("CFBundleShortVersionString") and manifest["build"] == info.get("CFBundleVersion")
            and re.fullmatch(r"\d+", manifest["build"]), "Bundle and manifest versions differ")
    require(manifest["iconSHA256"] == digest(bundle / "Contents/Resources/AppIcon.icns"), "Bundled icon differs from manifest")
    return dict(signedBinarySHA256=digest(bundle / MAIN), xmindCLISHA256=digest(bundle / XMIND),
                binaryBytes=(bundle / MAIN).stat().st_size, buildManifest=manifest)


def verify(bundle, record, source_hash):
    actual = signed_identity(bundle, source_hash)
    require(all(record.get(key) == value for key, value in actual.items()), f"Signed stage identity differs at {bundle}")


def pids(bundle):
    files = [bundle / item for item in (MAIN, XMIND) if (bundle / item).is_file()]
    require(files, f"No recognizable executable in {bundle}")
    probe = subprocess.run(["/usr/sbin/lsof", "-w", "-nP", "-t", "--", *files], text=True, capture_output=True)
    require(probe.returncode in (0, 1) and not probe.stderr.strip(), f"Cannot inspect running processes for {bundle}: {probe.stderr}")
    return probe.stdout.split()


def idle(bundle):
    active = pids(bundle)
    require(not active, f"App is in use (PID {', '.join(active)}), keeping {bundle}")


def paths(directory):
    dist = Path(directory).expanduser().resolve()
    app = Path(os.environ.get("AEXUS_MARGIN_INSTALL_DIR", "/Applications")).expanduser().resolve() / NAME
    bin_dir = Path(os.environ.get("AEXUS_MARGIN_BIN_DIR", Path.home() / ".local/bin")).expanduser().resolve()
    stage = dist / NAME
    for other in (app, Path("/Applications") / NAME):
        require(stage != other and other not in stage.parents and stage not in other.parents,
                "The staging directory must be separate from the installation")
    require(all(p != bin_dir and p not in bin_dir.parents for p in (stage, app)), "CLI links must live outside the bundles")
    return dist, stage, app, bin_dir


def replaceable_alias(link, app):
    """Recognized CLI symlink routes that can be atomically migrated to Reader.app."""
    if not link.is_symlink():
        return None
    raw = os.readlink(link)
    target = Path(os.path.normpath(link.parent / raw))
    roots = (Path("/Applications"), app.parent)
    if link.name == "aexus-margin":
        legacy_targets = {root / legacy / rel for root in roots for legacy in LEGACY_NAMES for rel in (CLI, MAIN)}
        if target in legacy_targets:
            return raw
        return None
    if link.name == "aexus-xmind":
        legacy_targets = {root / legacy / XMIND for root in roots for legacy in LEGACY_NAMES}
        if target in legacy_targets:
            return raw
        if target in {root / "Aexus Xmind.app" / XMIND for root in roots} and link.resolve() == target:
            donor = target.parents[2]
            if os.path.lexists(donor):
                if donor.is_symlink() or not (donor / PLIST).is_file():
                    return None
                try:
                    identifier = plistlib.loads((donor / PLIST).read_bytes()).get("CFBundleIdentifier")
                except plistlib.InvalidFileException:
                    return None
                if identifier != "com.aexus.xmind":
                    return None
            return raw
    return None


def publish(directory, candidate):
    dist, stage, _, _ = paths(directory)
    with lock_directory(dist):
        record = signed_identity(candidate, sources())
        require(version(candidate / MAIN) == record["buildManifest"]["version"], "Executable and manifest versions differ")
        record.update(xmindCLIVersion=version(candidate / XMIND, True), recordedAt=datetime.datetime.now().astimezone().isoformat())
        old = os.path.lexists(stage)
        if old:
            owned_info(stage)
            idle(stage)
        rename(candidate, stage, old)
        try:
            if old:
                idle(candidate)
            atomic_json(dist / "staged-identity.json", record)
        except BaseException:
            try:
                rename(stage, candidate, old)
            except OSError:
                (candidate.parent / "keep-recovery").touch()
                raise
            raise
    print(f"Verified staged {record['buildManifest']['version']} at {stage}")


def request_quit(app):
    # Only the default interactive installer requests a quit, scoped to the exact destination.
    code = '''
import AppKit
import Darwin
let target = URL(fileURLWithPath: CommandLine.arguments.last!).standardizedFileURL.resolvingSymlinksInPath()
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.aexus.marginreader").filter {
    $0.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == target
}
func wait(_ seconds: Double) {
    let end = Date().addingTimeInterval(seconds)
    while apps.contains(where: { !$0.isTerminated }) && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
}
for app in apps { _ = app.terminate() }
wait(10)
for app in apps where !app.isTerminated { _ = kill(app.processIdentifier, SIGTERM) }
wait(3)
'''
    subprocess.run(["/usr/bin/swift", "-", app], input=code, text=True, check=True)


def purge_old_installations(app, allow_quit=False):
    """Remove stale staging dirs and any older/duplicate com.aexus.marginreader bundles."""
    app_resolved = app.resolve()
    search_dirs = [app.parent.resolve()]
    if "AEXUS_MARGIN_INSTALL_DIR" not in os.environ:
        user_apps = (Path.home() / "Applications").resolve()
        if user_apps not in search_dirs:
            search_dirs.append(user_apps)
    extra_dirs = os.environ.get("AEXUS_MARGIN_EXTRA_SWEEP_DIRS", "")
    for raw in extra_dirs.split(os.pathsep):
        raw = raw.strip()
        if raw:
            resolved = Path(raw).expanduser().resolve()
            if resolved not in search_dirs:
                search_dirs.append(resolved)

    removed = []
    for folder in search_dirs:
        if not folder.is_dir():
            continue
        try:
            entries = sorted(folder.iterdir())
        except OSError:
            continue
        for entry in entries:
            name = entry.name
            if name.startswith(".aexus-margin-install-") and entry.is_dir() and not entry.is_symlink():
                in_use = False
                inner_candidates = [entry / NAME] + [
                    c for c in entry.iterdir()
                    if c.name.endswith(".app") and c.is_dir() and not c.is_symlink()
                ]
                seen_inner = set()
                for inner in inner_candidates:
                    if inner in seen_inner or not inner.is_dir():
                        continue
                    seen_inner.add(inner)
                    if not any((inner / item).is_file() for item in (MAIN, XMIND)):
                        continue
                    try:
                        if allow_quit and pids(inner):
                            request_quit(inner)
                        idle(inner)
                    except ValueError as err:
                        print(f"Skipping active staging dir {entry}: {err}", file=sys.stderr)
                        in_use = True
                        break
                    except subprocess.SubprocessError:
                        in_use = True
                        break
                if in_use:
                    continue
                shutil.rmtree(entry)
                removed.append(str(entry))
                continue
            if not name.endswith(".app"):
                continue
            if entry.is_symlink():
                try:
                    resolved_target = entry.resolve(strict=True)
                except OSError:
                    continue
                if resolved_target == app_resolved or not resolved_target.is_dir():
                    continue
                plist_path = resolved_target / PLIST
                if not plist_path.is_file():
                    continue
                try:
                    info = plistlib.loads(plist_path.read_bytes())
                except (OSError, plistlib.InvalidFileException, ValueError):
                    continue
                if info.get("CFBundleIdentifier") != IDENTIFIER:
                    continue
                if LSREGISTER.exists():
                    subprocess.run([LSREGISTER, "-u", entry], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                entry.unlink()
                removed.append(str(entry))
                continue
            if not entry.is_dir():
                continue
            try:
                if entry.resolve() == app_resolved:
                    continue
            except OSError:
                continue
            plist_path = entry / PLIST
            if not plist_path.is_file():
                continue
            try:
                info = plistlib.loads(plist_path.read_bytes())
            except (OSError, plistlib.InvalidFileException, ValueError):
                continue
            # STRICT SAFETY CHECK: never touch sibling apps or MarginNote 4!
            if info.get("CFBundleIdentifier") != IDENTIFIER:
                continue
            if any((entry / item).is_file() for item in (MAIN, XMIND)):
                if allow_quit:
                    try:
                        if pids(entry):
                            request_quit(entry)
                    except (ValueError, subprocess.SubprocessError):
                        pass
                try:
                    idle(entry)
                except ValueError as err:
                    print(f"Skipping running duplicate bundle {entry}: {err}", file=sys.stderr)
                    continue
            if LSREGISTER.exists():
                subprocess.run([LSREGISTER, "-u", entry], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            shutil.rmtree(entry)
            removed.append(str(entry))
    return removed


def purge_dist_artifacts(dist, keep_dist=False):
    """Purge dist/ staging directory and receipts unless keep_dist is explicitly enabled."""
    if keep_dist:
        return False
    dist_resolved = dist.resolve()
    if not dist_resolved.exists():
        return False
    protected_dirs = {
        Path("/").resolve(),
        ROOT.resolve(),
        Path.home().resolve(),
        Path("/tmp").resolve(),
        Path("/private/tmp").resolve(),
        Path("/Applications").resolve(),
        Path(tempfile.gettempdir()).resolve(),
    }
    if dist_resolved in protected_dirs:
        removed_any = False
        for known in ("staged-identity.json", "install-verification.json", NAME):
            target = dist_resolved / known
            if target.is_dir() and not target.is_symlink():
                shutil.rmtree(target)
                removed_any = True
            elif target.exists() or target.is_symlink():
                target.unlink()
                removed_any = True
        for stage_dir in dist_resolved.glob(".aexus-margin-stage.*"):
            if stage_dir.is_dir() and not stage_dir.is_symlink():
                shutil.rmtree(stage_dir)
                removed_any = True
        return removed_any
    shutil.rmtree(dist_resolved)
    return True


def install(directory, allow_quit, keep_dist=False):
    dist, stage, app, bin_dir = paths(directory)
    app.parent.mkdir(parents=True, exist_ok=True)
    removed_old = []
    with lock_directory(dist), lock_directory(app.parent):
        source_hash = sources()
        record = json.loads((dist / "staged-identity.json").read_text())
        verify(stage, record, source_hash)
        idle(stage)
        stage_id = stage.stat().st_ino
        old = os.path.lexists(app)
        old_id = None
        if old:
            owned_info(app)
            old_id = app.stat().st_ino
            if not allow_quit:
                idle(app)
        links = {bin_dir / "aexus-margin": app / CLI, bin_dir / "aexus-xmind": app / XMIND}
        replace_targets = {}
        for link, expected in links.items():
            if os.path.lexists(link):
                if link.is_symlink() and link.resolve() == expected.resolve():
                    continue
                previous_target = replaceable_alias(link, app)
                require(previous_target is not None, f"Unrelated CLI entry occupies {link}")
                replace_targets[link] = previous_target
        work = Path(tempfile.mkdtemp(prefix=".aexus-margin-install-", dir=app.parent))
        incoming = work / NAME
        installed = False
        keep_recovery = False
        created = []
        replaced_links = []
        try:
            subprocess.run(["/usr/bin/ditto", stage, incoming], check=True)
            verify(incoming, record, source_hash)
            if old:
                require(app.stat().st_ino == old_id and not app.is_symlink(), "Destination changed during verification")
                if allow_quit and pids(app):
                    request_quit(app)
                idle(app)
            rename(incoming, app, old)
            installed = True
            if old:
                require(not incoming.is_symlink() and incoming.stat().st_ino == old_id, "Destination changed during atomic replacement")
                owned_info(incoming)
                idle(incoming)
            verify(app, record, source_hash)
            bin_dir.mkdir(parents=True, exist_ok=True)
            for link, expected in links.items():
                if link in replace_targets:
                    previous_target = replace_targets[link]
                    require(replaceable_alias(link, app) == previous_target, f"The CLI link changed at {link}")
                    alias_work = Path(tempfile.mkdtemp(prefix=f".{link.name}-link-", dir=bin_dir))
                    backup = alias_work / "link"
                    backup.symlink_to(expected)
                    new_link_inode = backup.lstat().st_ino
                    rename(backup, link, True)
                    require(backup.is_symlink() and os.readlink(backup) == previous_target, f"The CLI link changed during replacement at {link}")
                    replaced_links.append((link, alias_work, backup, previous_target, new_link_inode))
                elif not os.path.lexists(link):
                    link.symlink_to(expected)
                    created.append(link)
                require(link.is_symlink() and link.resolve(strict=True) == expected.resolve(strict=True), f"CLI route differs at {link}")
            require(version(bin_dir / "aexus-margin") == record["buildManifest"]["version"], "Installed Margin CLI version differs")
            xmind = version(bin_dir / "aexus-xmind", True)
            require(record.get("xmindCLIVersion", xmind) == xmind, "Installed Xmind CLI version differs")
            if old:
                idle(incoming)
            require(stage.is_dir() and not stage.is_symlink() and stage.stat().st_ino == stage_id, "Stage changed during installation")
            idle(stage)
            require(sources() == source_hash, "Production sources changed during installation")
            if keep_dist:
                receipt = dict(record, installedAt=datetime.datetime.now().astimezone().isoformat(), installedBinary=str(app / MAIN),
                               cliPath=str(bin_dir / "aexus-margin"), cliResolved=str((bin_dir / "aexus-margin").resolve()),
                               xmindCLIPath=str(bin_dir / "aexus-xmind"), installedBinaryMatchesStaged=True, installedManifestMatchesStaged=True)
                atomic_json(dist / "install-verification.json", receipt)
        except BaseException:
            kept_alias_works = set()
            for link, alias_work, backup, previous_target, new_link_inode in reversed(replaced_links):
                if link.is_symlink() and link.lstat().st_ino == new_link_inode and os.readlink(link) == str(links[link]):
                    try:
                        rename(link, backup, True)
                    except OSError:
                        print(f"Preserved the original CLI link at {backup}", file=sys.stderr)
                        kept_alias_works.add(alias_work)
                elif backup.is_symlink() and os.readlink(backup) == previous_target:
                    print(f"CLI route changed externally; preserved the original link at {backup}", file=sys.stderr)
                    kept_alias_works.add(alias_work)
            replaced_links = [item for item in replaced_links if item[1] not in kept_alias_works]
            if installed:
                try:
                    rename(app, incoming, old)
                    if pids(incoming):
                        keep_recovery = True
                except BaseException:
                    keep_recovery = True
                    raise RuntimeError(f"Installation rollback needs attention; recovery bundle at {incoming}")
                finally:
                    for link in created:
                        if link.is_symlink() and os.readlink(link) == str(links[link]):
                            link.unlink()
            raise
        finally:
            for _, alias_work, _, _, _ in replaced_links:
                if alias_work.exists():
                    shutil.rmtree(alias_work)
            if not keep_recovery:
                shutil.rmtree(work)
            else:
                print(f"Preserved recovery bundle at {incoming}", file=sys.stderr)
        shutil.rmtree(stage)
        removed_old = purge_old_installations(app, allow_quit=allow_quit)
    purged_dist = purge_dist_artifacts(dist, keep_dist=keep_dist)
    if app.parent == Path("/Applications") and LSREGISTER.exists():
        subprocess.run([LSREGISTER, "-f", app], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    print(f"Installed and verified {record['buildManifest']['version']} at {app}")
    print(f"Purged old {IDENTIFIER} bundles/staging dirs: {len(removed_old)}")
    if keep_dist:
        print(f"Both signed CLI executables and their installed aliases match {dist / 'install-verification.json'}")
    elif purged_dist:
        print(f"Purged staging directory: {dist}")


if __name__ == "__main__":
    def interrupted(signum, _frame):
        raise InterruptedError(f"Interrupted by signal {signum}")
    signal.signal(signal.SIGTERM, interrupted)
    try:
        action, *args = sys.argv[1:]
        if action == "source":
            paths(args[0])
            print(sources())
        elif action == "manifest":
            write_manifest(Path(args[0]).resolve(), Path(args[1]).resolve(), args[2])
        elif action == "publish":
            publish(args[0], Path(args[1]).resolve())
        elif action == "install":
            keep_dist = ("--keep-dist" in args[1:]) or (os.environ.get("AEXUS_KEEP_DIST") == "1")
            install(args[0], "--allow-quit" in args[1:], keep_dist=keep_dist)
        else:
            raise ValueError(f"Unknown packaging operation {action}")
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.SubprocessError) as error:
        print(f"Installation error: {error}", file=sys.stderr)
        if isinstance(error, subprocess.CalledProcessError) and error.stderr:
            print(error.stderr, file=sys.stderr)
        sys.exit(1)
