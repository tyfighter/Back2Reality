"""
release.py - the download of a release: build/release/VERSION/b2r-windows-x64-VERSION.zip, b2r.exe with
the license

    python -I tools/release.py [COMMIT]          (default: HEAD)

The program is built from what is committed, unpacked without git, as GitHub's own archive of the
source is.  Its PDB and map stay beside the zip: what a crash report says, "exe+OFFSET", is looked up
there.  So a version is made once; to make it anew, remove its folder.  docs/tools.md "Making a
release" has the other steps.
"""
import hashlib
import io
import os
import re
import shutil
import subprocess
import sys
import tarfile
import zipfile

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
commit = sys.argv[1] if len(sys.argv) > 1 else 'HEAD'
tar = subprocess.run(['git', 'archive', commit], cwd=root, check=True, capture_output=True).stdout
with tarfile.open(fileobj=io.BytesIO(tar)) as t:
    version = re.search(rb'B2R_VERSION +"(.+?)"', t.extractfile('host/version.inc').read())[1].decode()
    keep = os.path.join(root, 'build', 'release', version)
    if os.path.exists(keep):
        sys.exit(keep + ' is there already')
    src = os.path.join(keep, 'src')
    t.extractall(src, filter='data')
with open(os.path.join(keep, 'build.log'), 'wb') as log:
    # _LINK_ adds to link.exe's options: the program names its PDB without a path
    subprocess.run(['powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', os.path.join(src, 'build.ps1')],
                   env=dict(os.environ, _LINK_='/pdbaltpath:%_PDB%'), stdout=log, stderr=log, check=True)
for name in 'b2r.exe', 'b2r.pdb', 'b2r.map':
    shutil.move(os.path.join(src, 'build', name), keep)
with open(os.path.join(src, 'LICENSE'), encoding='utf-8') as f:
    text = f.read()
name = os.path.join(keep, 'b2r-windows-x64-%s.zip' % version)
with zipfile.ZipFile(name, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    z.write(os.path.join(keep, 'b2r.exe'), 'b2r.exe')
    z.writestr('LICENSE.txt', text.replace('\n', '\r\n'))
shutil.rmtree(src)
with open(name, 'rb') as f:
    d = f.read()
print('%s: %d bytes, SHA-256 %s' % (name, len(d), hashlib.sha256(d).hexdigest()))
