"""Install or check the shared files in a checkout with a project adapter."""
import argparse
from pathlib import Path
import shutil

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--nightly', action='store_true')
parser.add_argument('--check', action='store_true')
parser.add_argument('repos', type=Path, nargs='+')
args = parser.parse_args()
source = Path(__file__).parent / ('nightly' if args.nightly else 'shared')
adapter = 'nightly-release' if args.nightly else 'rust-check'
drift = []
for repo in args.repos:
    if not (repo / '.github/actions' / adapter / 'action.yml').is_file():
        parser.error(f'{repo} needs a {adapter} action')
    files = [(source, src) for src in source.rglob('*')]
    if args.nightly and (repo / '.github/workflows/nightly.yml').is_file():
        common = source.parent / 'shared'
        files.extend((common, src) for src in (common / '.github/actions/compiler-cache').glob('*'))
    for base, src in files:
        if not src.is_file():
            continue
        dest = repo / src.relative_to(base)
        if args.check:
            if not dest.is_file() or dest.read_bytes() != src.read_bytes():
                drift.append(str(dest))
        else:
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, dest)
if drift:
    raise SystemExit('Out of sync\n' + '\n'.join(drift))
