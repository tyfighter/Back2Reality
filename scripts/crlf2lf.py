"""
crlf2lf.py DIR... - convert CRLF line endings to LF in every text file under DIR (in place).
A file counts as text when it has no NUL bytes.  Reports what it changed and which files it left
alone because they look binary but contain CRLF.  (The archived SPEC CPU92 tarballs carry DOS
line endings, which IRIX's make and sh reject.)
"""
import os
import sys

changed, binary = 0, []
for top in sys.argv[1:]:
    for root, dirs, files in os.walk(top):
        for f in files:
            p = os.path.join(root, f)
            b = open(p, 'rb').read()
            if b'\r\n' not in b:
                continue
            if b'\0' in b:
                binary.append(p)
                continue
            os.chmod(p, 0o644)
            open(p, 'wb').write(b.replace(b'\r\n', b'\n'))
            changed += 1
print('converted', changed, 'files; binary with CRLF left alone:', len(binary))
for p in binary[:20]:
    print('  ', p)
