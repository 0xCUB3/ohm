#!/usr/bin/env python3
"""Assemble a separate, signed Chromium host from built products: an isolated experiment by default, or Ohm's own product identity."""
import argparse
import hashlib
import json
import os
import re
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
from datetime import datetime, timezone

sys.path.insert(0, str(Path(__file__).resolve().parent))
from chromium_engine import ENGINE_HELPER_KINDS, ENGINE_HELPER_NAME, unknown_engine_helpers  # noqa: E402
import chromium_engine  # noqa: E402
import chromium_fork  # noqa: E402
from repository import REPOSITORY  # noqa: E402


# Chromium's browser-process device access (chrome/app/app-entitlements.plist);
# Ohm's own entitlements are applied over these.
ENGINE_APP_ENTITLEMENTS = {
    "com.apple.security.device.audio-input": True,
    "com.apple.security.device.bluetooth": True,
    "com.apple.security.device.camera": True,
    "com.apple.security.device.print": True,
    "com.apple.security.device.usb": True,
    "com.apple.security.personal-information.location": True,
    "com.apple.security.personal-information.photos-library": True,
}
JIT_ENTITLEMENT = "com.apple.security.cs.allow-jit"
BUNDLE_SUFFIXES = {".app", ".framework", ".xpc", ".appex", ".plugin", ".docktileplugin", ".bundle"}
MACHO_MAGICS = {b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"}
# The engine is built as Chromium and finds its helpers by their built names
# (chrome/BUILD.gn, chrome/common/chrome_constants.cc).
ENGINE_ALERTS_HELPER_SUFFIX = "Alerts).app"
# How the engine's localized InfoPlist.strings spell its product name.
ENGINE_PRODUCT_NAMES = ("Chromium", "क्रोमियम")
APPLICATION_ID = "com.apple.application-identifier"
TEAM_ID = "com.apple.developer.team-identifier"
SANDBOX_ENTITLEMENT = "com.apple.security.app-sandbox"
AUTOFILL_ENTITLEMENT = "com.apple.developer.authentication-services.autofill-credential-provider"
CREDENTIAL_PROVIDER = Path("Contents/PlugIns/OhmCredentialProviderExtension.appex")


def is_macho(path):
    with path.open("rb") as stream:
        return stream.read(4) in MACHO_MAGICS


def engine_helpers(frameworks):
    """The engine's helper apps, found once through its versioned framework."""
    return sorted(
        path for path in frameworks.glob("*.framework/Versions/*/Helpers/*.app")
        if not path.parent.parent.is_symlink())


def needs_jit(path):
    """Whether `path` is one of the engine's helpers whose V8 maps executable memory."""
    return path.stem.startswith(ENGINE_HELPER_NAME) and ENGINE_HELPER_KINDS.get(
        path.stem.removeprefix(ENGINE_HELPER_NAME), False)


def require_known_engine_helpers(frameworks):
    if unknown := unknown_engine_helpers(engine_helpers(frameworks)):
        raise SystemExit(f"Unknown engine helpers {unknown}: add each to ENGINE_HELPER_KINDS in chromium_engine.py "
                         "with the entitlements chrome/installer/mac/signing/parts.py gives it")


def signed_entitlements(path):
    """The entitlements `path` is signed with; unsigned code has none."""
    signed = subprocess.run(["codesign", "-d", "--entitlements", ":-", str(path)], capture_output=True).stdout
    return plistlib.loads(signed) if signed.strip() else {}


def read_profile(path):
    """The provisioning profile at `path`, or nothing when it isn't one."""
    decoded = subprocess.run(["security", "cms", "-D", "-i", str(path)], capture_output=True)
    return plistlib.loads(decoded.stdout) if decoded.returncode == 0 and decoded.stdout.strip() else {}


def provider_profile_problem(profile, identity, app_profile):
    """Why `profile` can't provision the credential provider of the app
    `identity`, whose own profile is `app_profile` if it has one."""
    granted = profile.get("Entitlements", {})
    team = (app_profile or profile).get("Entitlements", {}).get(TEAM_ID, "")
    expected = f"{team}.{identity}.credential-provider"
    if not team or granted.get(APPLICATION_ID) != expected or granted.get(TEAM_ID) != team:
        return f"it is for {granted.get(APPLICATION_ID, 'no app')}, not {expected}"
    if granted.get(AUTOFILL_ENTITLEMENT) is not True:
        return f"it does not grant {AUTOFILL_ENTITLEMENT}"
    expiration = profile.get("ExpirationDate")
    if not expiration or expiration.replace(tzinfo=timezone.utc) <= datetime.now(timezone.utc):
        return f"it expired on {expiration}"
    # One signature signs both, so a development profile can't serve a Developer ID app.
    if app_profile and not set(profile.get("DeveloperCertificates", [])) & set(
            app_profile.get("DeveloperCertificates", [])):
        return "it shares no signing certificate with the app's profile"
    return None


def find_provider_profile(explicit, app_path, app_profile, identity):
    """The credential provider's profile and its path: the `explicit` one, which
    must fit, or else the longest valid one beside the app's own at `app_path`."""
    if explicit:
        profile = read_profile(explicit)
        if problem := provider_profile_problem(profile, identity, app_profile):
            raise ValueError(f"{explicit} can't provision the credential provider: {problem}")
        return explicit, profile
    beside = app_path.parent.glob("*.provisionprofile") if app_path else ()
    fitting = [(path, profile) for path in sorted(beside)
               if not provider_profile_problem(profile := read_profile(path), identity, app_profile)]
    return max(fitting, key=lambda found: found[1]["ExpirationDate"], default=(None, None))


def host_entitlements(declared, app_profile, provider_profile):
    """The extension advertises Credential Exchange, but AuthenticationServices
    checks the host's own signature when it redeems the import token."""
    if not provider_profile and not declared.get(AUTOFILL_ENTITLEMENT):
        return declared
    if (app_profile or {}).get("Entitlements", {}).get(AUTOFILL_ENTITLEMENT) is not True:
        raise ValueError(f"The host's --provisioning-profile must grant {AUTOFILL_ENTITLEMENT}")
    return {**declared, AUTOFILL_ENTITLEMENT: True}


def provider_entitlements(repo, profile):
    """What the credential provider is signed with. macOS registers no
    extension outside the sandbox, and kills one that claims AutoFill
    without a profile granting it."""
    if not profile:
        return {SANDBOX_ENTITLEMENT: True}
    granted = profile["Entitlements"]
    declared = (repo / "OhmCredentialProviderExtension/CredentialExchange.entitlements").read_text()
    return {**plistlib.loads(declared.replace("$(AppIdentifierPrefix)", f"{granted[TEAM_ID]}.").encode()),
            SANDBOX_ENTITLEMENT: True, APPLICATION_ID: granted[APPLICATION_ID], TEAM_ID: granted[TEAM_ID]}


def require_provider_entitlements(bundle, expected):
    """Check the signed host or extension, including its embedded AutoFill profile."""
    signed = signed_entitlements(bundle)
    if missing := sorted(key for key, value in expected.items() if signed.get(key) != value):
        raise SystemExit(f"{bundle.name} is signed without its {', '.join(missing)}")
    if expected.get(AUTOFILL_ENTITLEMENT) and not (bundle / "Contents/embedded.provisionprofile").is_file():
        raise SystemExit(f"{bundle.name} claims AutoFill without a provisioning profile")


def require_helper_entitlements(frameworks):
    """A signed helper missing the JIT entitlement crashes as soon as V8 starts."""
    for helper in engine_helpers(frameworks):
        has_jit = signed_entitlements(helper).get(JIT_ENTITLEMENT, False)
        if has_jit != needs_jit(helper):
            raise SystemExit(f"{helper.name} is signed {'with' if has_jit else 'without'} the JIT entitlement")


def probe_copy(output, probe, identity, markers=()):
    """Clone the signed package to `probe` with only the host `markers` given,
    under its own identity, so it never reads the installed Ohm's
    preferences. Only the outer app is re-sealed, so the executable, the
    framework and the helpers are exactly the ones that ship."""
    subprocess.run(["ditto", str(output), str(probe)], check=True)
    for marker in chromium_fork.HOST_MARKERS:
        (probe / "Contents/Resources" / marker).unlink(missing_ok=True)
    for marker in markers:
        (probe / "Contents/Resources" / marker).write_text("Package probe.\n")
    (probe / "Contents/embedded.provisionprofile").unlink(missing_ok=True)
    # Launching the probe would register its copy as the installed Ohm's AutoFill.
    shutil.rmtree(probe / CREDENTIAL_PROVIDER, ignore_errors=True)
    info_path = probe / "Contents/Info.plist"
    with info_path.open("rb") as stream:
        info = plistlib.load(stream)
    info["CFBundleIdentifier"] += ".package-probe"
    with info_path.open("wb") as stream:
        plistlib.dump(info, stream)
    subprocess.run(["codesign", "--force", "--options", "runtime", "--sign", identity, str(probe)], check=True)


def require_package_renders_pages(output, identity):
    """Run the signed package's own helpers and require a page's JavaScript to run.

    Unsigned builds pass everything a hardened signature can break, so this is
    the check that a release can load pages at all. It runs a clone of the
    package with its host markers removed, which makes it plain headless
    Chromium."""
    # Resolved, because the temporary directory is reached through the /var
    # symlink and Chromium's sandbox refuses extensions for symlinked paths.
    with chromium_fork.launch_directory("ohm-package-probe-") as root:
        probe = root / "Probe.app"
        probe_copy(output, probe, identity)
        chromium_fork.check_renders_page(probe / "Contents/MacOS/Chromium", root, timeout=180)
    print("The signed package loaded a page.")


def require_package_opens_ohm_profile_folder(output, identity):
    """Launch the signed package as people do, with no profile folder: a
    product copy must open Ohm's own folder and a review copy must refuse.
    The copies keep the executable and framework that ship."""
    with chromium_fork.launch_directory("ohm-package-launch-") as root:
        product, experiment = root / "Product.app", root / "Experiment.app"
        probe_copy(output, product, identity, (chromium_fork.PRODUCT_HOST,))
        probe_copy(output, experiment, identity, (chromium_fork.EXPERIMENT_HOST,))
        chromium_fork.check_launches_without_profile_folder(product, experiment, root)
    print("Launched without a profile folder, the package opened Ohm's own; a review copy refused.")


def require_package_opens_previous_profiles(output, identity, repo):
    """Require the signed package's engine to open, unchanged, a profile the
    newest stable release's engine made in Ohm's folder: still signed in to
    a local site, with no tracked setting reset."""
    repository = os.environ.get("GITHUB_REPOSITORY") or REPOSITORY
    key = chromium_fork.stable_engine_key(repo, repository)
    if key == chromium_engine.engine_key(repo):
        print("This is the stable release's engine; there is no earlier profile to open.")
        return
    with chromium_fork.launch_directory("ohm-package-upgrade-") as root:
        previous = chromium_fork.published_engine(key, root / "previous", repository)
        probe = root / "Probe.app"
        probe_copy(output, probe, identity)
        chromium_fork.check_profile_upgrade(probe / "Contents/MacOS/Chromium", previous / "Contents/MacOS/Chromium",
                                            root)
    print(f"The package opened {chromium_engine.release_tag(key)}'s profile signed in, with no setting reset.")


def keep_languages(frameworks, languages):
    """Drop the engine's text in every other language, which Ohm's own
    interface doesn't have either. English stays, as the engine's fallback."""
    kept = {"en", *languages}
    for folder in frameworks.glob("*.framework/Versions/*/Resources/*.lproj"):
        # `pt_BR` and gendered variants such as `fr_FEMININE` follow their language.
        if (folder / "locale.pak").is_file() and re.split(r"[_-]", folder.stem)[0] not in kept:
            shutil.rmtree(folder)


def strip_local_symbols(output):
    """Remove the symbols only a debugger reads. Exported ones stay: the
    launcher and the engine find each other by name."""
    for path in sorted(output.rglob("*")):
        if path.is_file() and not path.is_symlink() and is_macho(path):
            subprocess.run(["strip", "-S", "-x", str(path)], check=True, stderr=subprocess.DEVNULL)


def thin_interface(framework):
    """Leave the interface framework what it runs with. Its resources are the
    app's own by then, and its modules and headers only serve a compiler."""
    for name in ("Modules", "Headers", "PrivateHeaders", "Helpers"):
        for path in (framework / name, *framework.glob(f"Versions/*/{name}")):
            if path.is_symlink():
                path.unlink()
            elif path.is_dir():
                shutil.rmtree(path)
    for resource in (framework / "Resources").resolve().iterdir():
        if resource.name != "Info.plist":
            shutil.rmtree(resource) if resource.is_dir() else resource.unlink()


def remove_engine_alerts_helper(frameworks):
    """Chromium posts alert-style notifications from an alerts helper app, one
    per helper flavor, with its own bundle identifier, which Notification
    Center lists as "Chromium". A host
    package replaces the engine's macOS notification bridge before the bridge
    creates that helper's launcher, and nothing else launches it, so the
    package leaves it out rather than ship an app that could register under
    another name."""
    for helper in engine_helpers(frameworks):
        if helper.stem.startswith(ENGINE_HELPER_NAME) and helper.name.endswith(ENGINE_ALERTS_HELPER_SUFFIX):
            shutil.rmtree(helper)


def identify_engine_helpers(frameworks, engine_identity, identity):
    """Give the engine's helpers the package's identity, as the engine gives
    them its own: `<app>.helper`, `<app>.helper.renderer`. macOS asks for and
    records local network access for the helper that runs the network
    service under the helper's own identifier, apart from the app's; with the
    engine's identifier, that answer was shared with every build of the
    engine, Chromium's own included. The engine finds its helpers by name and
    checks them by signing team, never by identifier."""
    for helper in engine_helpers(frameworks):
        info_path = helper / "Contents/Info.plist"
        with info_path.open("rb") as stream:
            info = plistlib.load(stream)
        built = info["CFBundleIdentifier"]
        if not built.startswith(f"{engine_identity}.helper"):
            raise SystemExit(f"{helper.name} has an identifier the engine doesn't give a helper: {built}")
        info["CFBundleIdentifier"] = identity + built.removeprefix(engine_identity)
        with info_path.open("wb") as stream:
            plistlib.dump(info, stream)


def name_engine_helpers(frameworks, product_name):
    """Show the engine's helpers as the product's wherever macOS names one
    from its bundle, the way Chromium names its own alert helper: a localized
    display name. Bundle and executable names and paths keep the engine's
    built names, which the engine resolves at run time. The name is
    localized for the helper's development region, the one localization
    Launch Services falls back to for every language, so the helper process
    keeps the language it runs in today."""
    for helper in engine_helpers(frameworks):
        if not helper.stem.startswith(ENGINE_HELPER_NAME):
            continue
        suffix = helper.stem.removeprefix(ENGINE_HELPER_NAME)
        with (helper / "Contents/Info.plist").open("rb") as stream:
            region = plistlib.load(stream)["CFBundleDevelopmentRegion"]
        strings = helper / f"Contents/Resources/{region}.lproj/InfoPlist.strings"
        strings.parent.mkdir(parents=True, exist_ok=True)
        strings.write_bytes(plistlib.dumps(
            {"CFBundleDisplayName": f"{product_name} Helper{suffix}"}, fmt=plistlib.FMT_BINARY))


def load_core_at_launch(executable, core="@executable_path/../Frameworks/OhmKernel.Native.dylib"):
    """Have `executable` load Ohm's core as the system starts it.

    The engine's launcher opens Ohm's interface, and the core with it, once it
    runs. The system then copies each table of theirs into memory, 8 MB for
    the core, where it reads those of a library loaded at launch from disk as
    they are used. The launcher's header has room for one more library; without
    it, the core loads as before."""
    with tempfile.TemporaryDirectory(prefix="ohm-launcher-") as temporary:
        machines = subprocess.check_output(["lipo", "-archs", str(executable)], text=True).split()
        if len(machines) == 1:
            executable.write_bytes(loading_library(executable.read_bytes(), core.encode()))
            return
        slices = [Path(temporary) / machine for machine in machines]
        for piece in slices:
            subprocess.run(["lipo", "-thin", piece.name, "-output", str(piece), str(executable)], check=True)
            piece.write_bytes(loading_library(piece.read_bytes(), core.encode()))
        subprocess.run(["lipo", "-create", *map(str, slices), "-output", str(executable)], check=True)


def loading_library(image, name):
    """The 64-bit Mach-O `image` loading the library `name` too, or as it was
    when its header has no room."""
    segment, load_library = 0x19, 0xC
    count, size = struct.unpack_from("<2I", image, 16)
    end, start = 32, len(image)
    for _ in range(count):
        command, length = struct.unpack_from("<2I", image, end)
        if command == segment:
            sections, = struct.unpack_from("<I", image, end + 64)
            offsets = (struct.unpack_from("<I", image, end + 72 + 80 * i + 48)[0] for i in range(sections))
            start = min([start, *filter(None, offsets)])
        end += length
    text = name + bytes(8 - len(name) % 8)
    added = struct.pack("<6I", load_library, 24 + len(text), 24, 2, 0, 0) + text
    if end + len(added) > start or any(image[end:end + len(added)]):
        return image
    return (image[:16] + struct.pack("<2I", count + 1, size + len(added)) + image[24:end] + added
            + image[end + len(added):])


def name_product_in_localized_info(resources, product_name, own_keys=()):
    """The engine's localized Info.plist strings supply the text macOS shows
    in camera, microphone, location, Bluetooth and passkey prompts, and they
    name Chromium. Name the product there instead and drop Chromium's version
    line; its copyright notice and file-type names stay."""
    for strings in sorted(resources.glob("*.lproj/InfoPlist.strings")):
        values = json.loads(subprocess.check_output(
            ["plutil", "-convert", "json", "-o", "-", str(strings)]))
        values.pop("CFBundleGetInfoString", None)
        # What the product says itself isn't covered by the engine's text.
        for key in own_keys:
            values.pop(key, None)
        for key, value in values.items():
            if key.endswith("UsageDescription"):
                for name in ENGINE_PRODUCT_NAMES:
                    value = value.replace(name, product_name)
                values[key] = value
        strings.write_bytes(plistlib.dumps(values, fmt=plistlib.FMT_BINARY))


def is_bundle_executable(path):
    # An app or XPC service's own executable, or a framework's versioned binary,
    # is signed together with its bundle.
    if path.parent.name == "MacOS" and path.parent.parent.name == "Contents":
        return True
    return path.parent.parent.name == "Versions" and path.parent.parent.parent.name == f"{path.name}.framework"


def signing_order(output):
    """Sign loose code before the nested bundles that seal it."""
    depth = lambda path: len(path.parts)
    code = [path for path in output.rglob("*") if not path.is_symlink()]
    loose = [path for path in code if path.is_file() and is_macho(path) and not is_bundle_executable(path)]
    # A bundle of resources alone, such as a package's fonts, holds nothing to
    # sign; what seals it is the bundle around it.
    bundles = [path for path in code if path.is_dir() and path.suffix in BUNDLE_SUFFIXES
               and any(is_macho(file) for file in path.rglob("*") if file.is_file())]
    return sorted(loose, key=depth, reverse=True) + sorted(bundles, key=depth, reverse=True)


def sign_for_distribution(output, identity, entitlements):
    """Sign every piece of code for notarization, innermost first: loose
    executables and libraries, then bundles, then the app. Everything gets the
    hardened runtime and a secure timestamp; the engine's JIT helpers keep the
    one exception they need, and `entitlements` holds other bundles' by path."""
    def codesign(path, entitlements=None):
        command = ["codesign", "--force", "--timestamp", "--options", "runtime", "--sign", identity]
        with tempfile.TemporaryDirectory(prefix="ohm-distribution-sign-") as temporary:
            if entitlements:
                plist = Path(temporary) / "entitlements.plist"
                plist.write_bytes(plistlib.dumps(entitlements))
                command += ["--entitlements", str(plist)]
            subprocess.run(command + [str(path)], check=True)

    for path in signing_order(output):
        codesign(path, {JIT_ENTITLEMENT: True} if path.is_dir() and needs_jit(path) else entitlements.get(path))
    codesign(output, entitlements.get(output))


def set_engine_apart(output, destination, identity, base_url, codesign_options, key, archive=None):
    """Move the engine out of the app, into an archive the app fetches once a
    page first needs Chromium. The engine keeps its signature, in a bundle under
    the app's identifier, which its helpers read theirs from. The app names the
    archive and its checksum, so it takes no other. With `archive`, one made
    before from the same engine, the app names that, and a person who has it
    downloads nothing again."""
    framework = next((output / "Contents/Frameworks").glob("* Framework.framework"))
    binary = next((framework / "Versions").glob(f"[0-9]*/{framework.stem}"))
    relative = Path("OhmChromium.bundle/Contents/Frameworks") / binary.relative_to(framework.parent)
    destination.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="ohm-engine-", dir=destination) as temporary:
        bundle = Path(temporary) / "OhmChromium.bundle"
        if archive:
            shutil.rmtree(framework)
            subprocess.run(["tar", "-xJf", str(archive), "-C", temporary], check=True)
            with (bundle / "Contents/Info.plist").open("rb") as stream:
                made = plistlib.load(stream)
            if made.get("OhmChromiumEngineKey") != key or made.get("CFBundleIdentifier") != identity:
                raise SystemExit(f"{archive.name} isn't this app's engine; it was made from {made}")
        else:
            (bundle / "Contents/Frameworks").mkdir(parents=True)
            with (bundle / "Contents/Info.plist").open("wb") as stream:
                plistlib.dump({"CFBundleIdentifier": identity, "CFBundlePackageType": "BNDL",
                               "CFBundleShortVersionString": binary.parent.name, "OhmChromiumEngineKey": key}, stream)
            framework.rename(bundle / "Contents/Frameworks" / framework.name)
            subprocess.run(["codesign", "--force", *codesign_options, str(bundle)], check=True)
            archive = Path(temporary) / "engine.tar.xz"
            subprocess.run(["tar", "--options", "xz:threads=0", "-cJf", str(archive), "-C", temporary, bundle.name],
                           check=True, env={**os.environ, "COPYFILE_DISABLE": "1"})
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(bundle)], check=True)
        if not (Path(temporary) / relative).is_file():
            raise SystemExit(f"{archive.name} holds another version of the engine")
        checksum = hashlib.sha256(archive.read_bytes()).hexdigest()
        name = f"OhmChromium-{checksum[:20]}.tar.xz"
        package = {"id": checksum[:20], "version": binary.parent.name, "framework": relative.as_posix(),
                   "sha256": checksum, "size": archive.stat().st_size,
                   "sizeOnDisk": sum(path.lstat().st_size for path in bundle.rglob("*") if not path.is_symlink())}
        if base_url:
            package["url"] = f"{base_url.rstrip('/')}/{name}"
        if archive.parent == Path(temporary):
            archive.rename(destination / name)
        elif archive.resolve() != (destination / name).resolve():
            shutil.copy2(archive, destination / name)
    (output / "Contents/Resources/Ohm-Chromium-Engine.json").write_text(json.dumps(package, indent=2) + "\n")
    entitlements = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", str(output)],
                                  capture_output=True, check=True).stdout
    with tempfile.TemporaryDirectory(prefix="ohm-engine-sign-") as temporary:
        path = Path(temporary) / "entitlements.plist"
        path.write_bytes(entitlements)
        subprocess.run(["codesign", "--force", *codesign_options, "--entitlements", str(path), str(output)], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(output)], check=True)
    print(f"The engine is apart, in {destination / name}.")


def project_setting(repo, name):
    """The one value project.yml gives build setting `name` at its default level."""
    matches = re.findall(rf"^(\s*){name}:\s*([A-Za-z0-9.-]+)\s*$",
                         (repo / "project.yml").read_text(), re.MULTILINE)
    if not matches:
        raise SystemExit(f"project.yml must give {name} one value; found []")
    indent = min(len(spaces) for spaces, _ in matches)
    values = {value for spaces, value in matches if len(spaces) == indent}
    if len(values) != 1:
        raise SystemExit(f"project.yml must give {name} one value; found {sorted(values)}")
    return values.pop()


def default_update_channel(repo):
    override = os.environ.get("OHM_DEFAULT_UPDATE_CHANNEL", "").strip()
    return override or project_setting(repo, "OHM_DEFAULT_UPDATE_CHANNEL")


def source_commit(repo):
    """The short hash of the commit the product is built from, which its problem reports name."""
    override = os.environ.get("OHM_GIT_COMMIT", "").strip()
    return override or subprocess.run(["git", "-C", str(repo), "rev-parse", "--short", "HEAD"],
                                      capture_output=True, text=True, check=True).stdout.strip()


def minimum_system_version(engine_info, ui_info):
    """Launch Services and Sparkle must require every bundled component's OS."""
    versions = [info["LSMinimumSystemVersion"] for info in (engine_info, ui_info)]
    for version in versions:
        if not isinstance(version, str) or not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", version):
            raise ValueError(f"Invalid minimum macOS version: {version!r}")
    return max(versions, key=lambda version: tuple(int(part) for part in version.split(".")))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--browser", required=True, type=Path, help="Built Chromium.app with the Ohm overlay")
    parser.add_argument("--signing-identity", required=True,
                        help="Stable Apple Development or Developer ID signing identity; ad-hoc is rejected")
    parser.add_argument("--provisioning-profile", type=Path, help="Profile granting this app access to Ohm CloudKit")
    parser.add_argument("--extension-provisioning-profile", type=Path,
                        help="Profile granting the product's credential provider AutoFill "
                             "(default: a valid one beside --provisioning-profile)")
    parser.add_argument("--baseline", action="store_true", help="Package the stock baseline without the Ohm host libraries")
    parser.add_argument("--product", action="store_true",
                        help="Package Ohm's own desktop identity from OhmChromiumUIProduct: browser registration, "
                             "document types and the Sparkle update feed instead of the isolated review identity")
    parser.add_argument("--entitlements", type=Path,
                        help="Resolved entitlements plist for the product identity; build-setting variables must already be expanded")
    parser.add_argument("--ui", type=Path, help="Built OhmChromiumUI.framework or OhmChromiumUIProduct.framework")
    parser.add_argument("--core", type=Path, help="Published OhmKernel.Native.dylib")
    parser.add_argument("--output", required=True, type=Path, help="New absolute .app path outside /Applications")
    parser.add_argument("--distribution", action="store_true",
                        help="Sign for notarization: hardened runtime, secure timestamps and the engine's helper entitlements")
    parser.add_argument("--without-updates", action="store_true",
                        help="Allow a distribution package with no update feed, for a person's own Macs")
    parser.add_argument("--engine-apart", type=Path, metavar="FOLDER",
                        help="Leave Chromium out of a distribution package and write it here, as the archive the app fetches")
    parser.add_argument("--engine-archive", type=Path, metavar="FILE",
                        help="An archive --engine-apart made before from this engine, published already, for the app to name")
    parser.add_argument("--engine-url", metavar="URL", help="Where the archive --engine-apart writes will be published")
    parser.add_argument("--languages", metavar="CODE,...",
                        help="Keep the engine's text only in English and these languages (default: every language)")
    args = parser.parse_args()
    if args.signing_identity.strip() in ("", "-"):
        parser.error("Use a stable signing identity so keychain access survives rebuilds")
    repo = Path(__file__).resolve().parents[2]
    output = args.output
    if not output.is_absolute() or output.exists() or output.suffix != ".app":
        parser.error("The output must be a new absolute .app path")
    if output.resolve().is_relative_to(Path("/Applications")) or output.resolve().is_relative_to(repo):
        parser.error("Keep experimental browser products outside /Applications and the repository")
    browser = args.browser.resolve()
    ui = args.ui.resolve() if args.ui else None
    core = args.core.resolve() if args.core else None
    if args.baseline and (ui or core):
        parser.error("A baseline package must not include host libraries")
    if args.baseline and args.product:
        parser.error("The stock baseline has no Ohm product identity")
    if args.extension_provisioning_profile and not args.product:
        parser.error("Only the product identity carries the credential provider")
    if args.engine_apart and not (args.product and args.distribution):
        parser.error("Only a product's distribution package leaves its engine apart")
    if args.entitlements and not args.product:
        parser.error("Entitlements belong to the product identity; review packages preserve the existing signature")
    if not (browser / "Contents/Info.plist").is_file():
        parser.error("Provide a built Chromium app")
    if not args.baseline:
        try:
            chromium_fork.require_ohm_launch(browser)
        except ValueError as error:
            parser.error(str(error))
    if not args.baseline and (ui is None or core is None or not core.is_file()
                              or not (ui / "Resources/Info.plist").is_file()):
        parser.error("Provide the linked browser, native UI framework, and NativeAOT library")
    # The Mac app's own Info.plist names the product, its browser registration
    # and its optional CloudKit and update identity.
    with (repo / "OhmMac/Configuration/Ohm-Info.plist").open("rb") as stream:
        ohm_info = plistlib.load(stream)
    if not args.baseline:
        with (ui / "Resources/Info.plist").open("rb") as stream:
            ui_info = plistlib.load(stream)
        ui_executable = ui_info.get("CFBundleExecutable", "")
        if not ui_executable or not (ui / ui_executable).is_file():
            parser.error("The native UI framework has no linked executable")
        # Only the product target compiles without review isolation and carries
        # its marker resource. Read which composition this is instead of
        # trusting the path it was built at.
        is_product_framework = (ui / "Resources/Ohm-Native-Host").is_file()
        if args.product and not is_product_framework:
            parser.error("Build OhmChromiumUIProduct for a product package; this framework is the isolated review composition")
        if not args.product and is_product_framework:
            parser.error("Build OhmChromiumUI for a review package; this framework is the normal product composition")
    identity = (
        project_setting(repo, "OHM_MAC_BUNDLE_IDENTIFIER") if args.product
        else "com.pauldavis.ohm.chromium-baseline" if args.baseline
        else "com.pauldavis.ohm.control-plane.chromium")
    product_entitlements = {}
    if args.entitlements:
        with args.entitlements.open("rb") as stream:
            product_entitlements = plistlib.load(stream)
        unexpanded = sorted(
            key for key, value in product_entitlements.items()
            if isinstance(value, str) and "$(" in value)
        if unexpanded:
            parser.error(f"Expand these entitlement build settings before packaging: {', '.join(unexpanded)}")
    cloud_entitlements = profile = None
    if args.provisioning_profile:
        if args.baseline:
            parser.error("CloudKit is only supported by the native Ohm composition")
        profile = plistlib.loads(subprocess.check_output(
            ["security", "cms", "-D", "-i", str(args.provisioning_profile)]))
        granted = profile.get("Entitlements", {})
        application_id = granted.get("com.apple.application-identifier", "")
        team = granted.get("com.apple.developer.team-identifier", "")
        expected_id = team + "." + identity
        container = ohm_info.get("OhmCloudKitContainerIdentifier")
        if not container:
            parser.error("The Mac app's Info.plist names no CloudKit container to provision")
        expiration = profile.get("ExpirationDate")
        # A product profile may carry either environment; an experiment profile
        # stays on development so it can never reach production records.
        environments = granted.get("com.apple.developer.icloud-container-environment", [])
        if isinstance(environments, str):
            environments = [environments]
        push = granted.get("com.apple.developer.aps-environment")
        cloud_environment = next(
            (value for value in ("Production", "Development") if value in environments), None)
        if args.product:
            granted_environment = cloud_environment is not None and push in ("development", "production")
        else:
            granted_environment = "Development" in environments and push == "development"
            cloud_environment = "Development"
        if (not team or application_id != expected_id or not expiration
                or expiration.replace(tzinfo=timezone.utc) <= datetime.now(timezone.utc)
                or container not in granted.get("com.apple.developer.icloud-container-identifiers", [])
                or not granted_environment):
            parser.error(f"The profile must grant {identity} CloudKit and push access")
        service = granted.get("com.apple.developer.icloud-services", [])
        if service != "*" and "CloudKit" not in service:
            parser.error("The provisioning profile does not grant CloudKit")
        cloud_entitlements = {
            "com.apple.application-identifier": application_id,
            "com.apple.developer.team-identifier": team,
            "com.apple.developer.icloud-container-identifiers": [container],
            "com.apple.developer.icloud-container-environment": cloud_environment,
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.aps-environment": push,
        }
    provider_profile_path = provider_profile = None
    if args.product:
        try:
            provider_profile_path, provider_profile = find_provider_profile(
                args.extension_provisioning_profile, args.provisioning_profile, profile, identity)
            product_entitlements = host_entitlements(product_entitlements, profile, provider_profile)
        except ValueError as error:
            parser.error(str(error))
        if args.distribution and not provider_profile:
            parser.error(f"No valid profile for {identity}.credential-provider is beside the app's; without one, "
                         "macOS never lists Ohm in AutoFill or Passwords. Pass --extension-provisioning-profile")
    # APFS clones avoid another complete copy of Chromium's framework while
    # retaining independent files for signing. No input bundle is modified.
    output.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["cp", "-cR", str(browser), str(output)], check=True)
    frameworks = output / "Contents/Frameworks"
    if not args.baseline:
        subprocess.run(["ditto", str(ui), str(frameworks / ui.name)], check=True)
        shutil.copy2(core, frameworks / "OhmKernel.Native.dylib")
        load_core_at_launch(output / "Contents/MacOS/Chromium")
    resources = output / "Contents/Resources"
    resources.mkdir(exist_ok=True)
    if not args.baseline:
        # Ohm's existing views resolve assets and catalogs through Bundle.main.
        # Preserve those resources when its window composition is framework-hosted.
        for resource in (ui / "Resources").iterdir():
            if resource.name == "Info.plist":
                continue
            subprocess.run(["ditto", str(resource), str(resources / resource.name)], check=True)
        sparkle = ui.parent / "Sparkle.framework"
        if not sparkle.is_dir():
            parser.error("The native UI build must supply Sparkle.framework beside the host framework")
        subprocess.run(["ditto", str(sparkle), str(frameworks / "Sparkle.framework")], check=True)
        # The UI framework compiles the app icon and names it in its Info.plist.
        icon = resources / f"{ui_info.get('CFBundleIconFile', '')}.icns"
        dock_plugin = ui.parent / "OhmDockTilePlugin.docktileplugin"
        if not icon.is_file() or not dock_plugin.is_dir():
            parser.error("The native UI build must supply its app icon and OhmDockTilePlugin.docktileplugin")
        plugins = output / "Contents/PlugIns"
        plugins.mkdir(exist_ok=True)
        subprocess.run(["ditto", str(dock_plugin), str(plugins / dock_plugin.name)], check=True)
        # What lists Ohm in the system's AutoFill settings and as a place the
        # Passwords app can export to. An experiment never registers for either.
        if args.product:
            provider = ui.parent / CREDENTIAL_PROVIDER.name
            if not provider.is_dir():
                parser.error(f"The native UI build must supply {provider.name}")
            subprocess.run(["ditto", str(provider), str(plugins / provider.name)], check=True)
        # Ask's agents reach the browser through `ohm`, and other Macs through
        # `ohmd`. The framework target builds both as the app target does.
        if args.product:
            helpers = output / "Contents/Helpers"
            helpers.mkdir(exist_ok=True)
            for name in ("ohm", "ohmd"):
                tool = ui / "Versions/A/Helpers" / name
                if not tool.is_file():
                    parser.error(f"The native UI build must supply {name}")
                shutil.copy2(tool, helpers / name)
        # A package's resources, such as the fonts of formulas, whose absence
        # ends the app when it first needs them.
        packages = sorted(ui.parent.glob("*_*.bundle"))
        if not packages:
            parser.error("The native UI build must supply its packages' resource bundles")
        for package in packages:
            subprocess.run(["ditto", str(package), str(resources / package.name)], check=True)
        # Chromium's native menus also resolve its legacy app.icns resource.
        shutil.copy2(icon, resources / "app.icns")
    if args.product:
        # The product hosts the native UI on every launch, including the ones
        # that carry no switches: Finder, a login item, the default-browser
        # role and Dock reopen.
        (resources / "Ohm-Native-Host").write_text("Native Ohm host composition.\n")
    else:
        (resources / "Ohm-Isolated-Experiment").write_text("Explicit experimental profile required.\n")
    if args.ui:
        (resources / "Ohm-App-Owned-Host").write_text("Ohm starts engines on demand.\n")
    shutil.copy2(repo / "OhmEngines/Chromium/ThirdParty/Mori-LICENSE", resources / "Ohm-Mori-LICENSE.txt")
    info_path = output / "Contents/Info.plist"
    with info_path.open("rb") as stream:
        info = plistlib.load(stream)
    engine_identity = info["CFBundleIdentifier"]
    info["CFBundleIdentifier"] = identity
    info["CFBundleDisplayName"] = (
        ohm_info["CFBundleDisplayName"] if args.product
        else "Ohm Chromium Baseline" if args.baseline
        else "Ohm Chromium Experiment")
    info["CFBundleName"] = info["CFBundleDisplayName"]
    if not args.baseline:
        info["OhmChromiumEngineVersion"] = info["CFBundleShortVersionString"]
        info["CFBundleShortVersionString"] = ui_info["CFBundleShortVersionString"]
        info["CFBundleVersion"] = ui_info["CFBundleVersion"]
        info["LSMinimumSystemVersion"] = minimum_system_version(info, ui_info)
        info["CFBundleIconFile"] = icon.stem
        info["CFBundleIconName"] = ui_info.get("CFBundleIconName", icon.stem)
        info["NSDockTilePlugIn"] = "OhmDockTilePlugin.docktileplugin"
        info["OhmAppIconPreferenceDomain"] = info["CFBundleIdentifier"]
        # Chromium's scripting dictionary names Chromium's application class,
        # which Ohm's application is not. Once any script loaded it, a quit
        # Apple Event (the updater's relaunch, the Dock's Quit, a logout) found
        # no application to quit; without it, AppKit handles the quit itself.
        info.pop("NSAppleScriptEnabled", None)
        # Chromium has macOS mark all it writes as downloaded, which its helper
        # processes inherit: a program Ask's agent builds would then not run.
        # Both engines mark what the person downloads themselves.
        info.pop("LSFileQuarantineEnabled", None)
        info.pop("OSAScriptingDefinition", None)
        if "OhmCloudKitContainerIdentifier" in ohm_info:
            info["OhmCloudKitContainerIdentifier"] = ohm_info["OhmCloudKitContainerIdentifier"]
    if args.product:
        # Ohm's own browser registration, document handling, handoffs, device
        # discovery, update feed and privacy prompt text. The keys stay owned by the app's Info.plist;
        # nothing is restated here.
        for key, value in ohm_info.items():
            if isinstance(value, str) and "$(" in value:
                continue
            if (key.startswith("SU") or key.endswith("UsageDescription")
                    or key in ("CFBundleURLTypes", "CFBundleDocumentTypes", "NSBonjourServices", "NSUserActivityTypes",
                               "NSAppTransportSecurity", "UTExportedTypeDeclarations", "LSApplicationCategoryType")):
                info[key] = value
        info["LSEnvironment"] = {**info.get("LSEnvironment", {}), **ohm_info["LSEnvironment"]}
        # Ohm's Info.plist leaves the channel to its target's build setting;
        # a packaged product follows that same default, read from project.yml
        # unless OHM_DEFAULT_UPDATE_CHANNEL overrides it.
        info["OhmDefaultUpdateChannel"] = default_update_channel(repo)
        info["OhmGitCommit"] = source_commit(repo)
        # A local product may ship with updates off, as the WebKit app does; a
        # distributed one must be able to update.
        if args.distribution and not args.without_updates and (
                "SUFeedURL" not in info or "SUPublicEDKey" not in info):
            parser.error("The Mac app's Info.plist must supply the Sparkle feed and public key for distribution")
    else:
        # This experiment must not register as the system HTTP/HTTPS handler.
        info.pop("CFBundleURLTypes", None)
        info.pop("CFBundleDocumentTypes", None)
    with info_path.open("wb") as stream:
        plistlib.dump(info, stream)
    if not args.baseline:
        # The system names a host package after its own identity, never the
        # engine's: in Notifications, privacy prompts and process lists.
        require_known_engine_helpers(frameworks)
        remove_engine_alerts_helper(frameworks)
        identify_engine_helpers(frameworks, engine_identity, identity)
        name_engine_helpers(frameworks, info["CFBundleDisplayName"])
        name_product_in_localized_info(resources, info["CFBundleDisplayName"], [
            key for key in ohm_info if args.product and key.endswith("UsageDescription")])
    if args.product:
        if args.languages:
            keep_languages(frameworks, args.languages.split(","))
        thin_interface(frameworks / ui.name)
        strip_local_symbols(output)
    if cloud_entitlements:
        shutil.copy2(args.provisioning_profile, output / "Contents/embedded.provisionprofile")
    if provider_profile:
        shutil.copy2(provider_profile_path, output / CREDENTIAL_PROVIDER / "Contents/embedded.provisionprofile")
    entitlements = {output: {**product_entitlements, **(cloud_entitlements or {})}}
    if args.product:
        entitlements[output / CREDENTIAL_PROVIDER] = provider_entitlements(repo, provider_profile)
    if args.distribution:
        if args.product:
            entitlements[output] = {**ENGINE_APP_ENTITLEMENTS, **entitlements[output]}
        sign_for_distribution(output, args.signing_identity, entitlements)
    else:
        for target in [*signing_order(output), output]:
            if added := entitlements.get(target):
                with tempfile.TemporaryDirectory(prefix="ohm-local-sign-") as temporary:
                    path = Path(temporary) / "entitlements.plist"
                    path.write_bytes(plistlib.dumps({**signed_entitlements(target), **added}))
                    subprocess.run(["codesign", "--force", "--sign", args.signing_identity,
                                    "--preserve-metadata=flags,runtime", "--entitlements", str(path), str(target)], check=True)
                continue
            subprocess.run(["codesign", "--force", "--sign", args.signing_identity, "--preserve-metadata=entitlements,flags,runtime", str(target)], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(output)], check=True)
    if args.product:
        require_provider_entitlements(output / CREDENTIAL_PROVIDER, entitlements[output / CREDENTIAL_PROVIDER])
    if args.distribution and not args.baseline:
        require_helper_entitlements(frameworks)
        try:
            require_package_renders_pages(output, args.signing_identity)
            require_package_opens_ohm_profile_folder(output, args.signing_identity)
            try:
                require_package_opens_previous_profiles(output, args.signing_identity, repo)
            except ValueError as error:
                # A person's own build may come before any engine is published.
                if not (args.without_updates and "is not published" in str(error)):
                    raise
                print(f"Did not check a profile upgrade: {error}.")
        except ValueError as error:
            raise SystemExit(str(error)) from None
    if args.engine_apart:
        set_engine_apart(output, args.engine_apart.resolve(), identity, args.engine_url,
                         ["--timestamp", "--options", "runtime", "--sign", args.signing_identity],
                         chromium_engine.engine_key(repo), args.engine_archive and args.engine_archive.resolve())
    if args.product:
        if provider_profile:
            require_provider_entitlements(output, {AUTOFILL_ENTITLEMENT: True})
        print(f"Packaged {output} as {identity}. It launches without switches and registers "
              "for HTTP, HTTPS and HTML documents once it is installed and its signature is accepted. "
              "Distribution still requires signing and provisioning that identity.")
        return
    mode = "" if args.baseline else "--ohm-control-plane and "
    print(f"Packaged {output}. Launch its executable with {mode}an explicit experimental --user-data-dir.")


if __name__ == "__main__":
    main()
