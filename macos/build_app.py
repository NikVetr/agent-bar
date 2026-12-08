"""Build a local Agent Bar application with the collector from a Python environment."""
import argparse
import plistlib
import shutil
import subprocess
import tempfile
from pathlib import Path


def build(python: Path, output: Path) -> None:
    # resolve() would discard the virtual environment by following its Python symlink.
    python = python.expanduser().absolute()
    output = output.expanduser().absolute()
    if output.exists():
        raise FileExistsError(f'{output} already exists. Choose an empty build destination.')
    version = subprocess.check_output(
        [str(python), '-c', 'from importlib.metadata import version; print(version("agent-bar"))'], text=True
    ).strip()
    source = Path(__file__).resolve().parent
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temporary:
        bundle = Path(temporary) / 'Agent Bar.app'
        contents = bundle / 'Contents'
        executable = contents / 'MacOS/AgentBar'
        executable.parent.mkdir(parents=True)
        with (contents / 'Info.plist').open('wb') as stream:
            plistlib.dump({
                'CFBundleIdentifier': 'dev.vetr.agent-bar.prototype', 'CFBundleName': 'Agent Bar',
                'CFBundleExecutable': executable.name, 'CFBundlePackageType': 'APPL',
                'CFBundleIconFile': 'AgentBar.icns',
                'CFBundleShortVersionString': version, 'CFBundleVersion': '1', 'LSUIElement': True,
                'AgentBarPython': str(python),
            }, stream)
        shutil.copytree(source / 'Panel', contents / 'Resources/Panel', ignore=shutil.ignore_patterns('*.d.ts'))
        shutil.copyfile(source / 'AgentBar.icns', contents / 'Resources/AgentBar.icns')
        subprocess.run(['xcrun', 'swiftc', '-j', '1', *sorted(source.glob('*.swift')), '-o', executable], check=True)
        subprocess.run(['codesign', '--force', '--sign', '-', bundle], check=True)
        subprocess.run(['codesign', '--verify', '--strict', bundle], check=True)
        bundle.rename(output)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('python', type=Path, help='Python with agent-bar installed')
    parser.add_argument('output', type=Path, help='Destination, for example ~/Applications/Agent Bar.app')
    args = parser.parse_args()
    build(args.python, args.output)
