# -*- coding: utf-8 -*-
"""plexwords.py FILE...: Sonora's own check for the private-names list's "plex" entry.

Sonora is a Plex player, so the bare word is everywhere and the release exempts it.
Every longer word containing it must be one of the public ones below; anything else
(a server's name, say) stops the release. Prints only the files, never the words.
"""
import re, sys

WORD = re.compile(r'[A-Za-z0-9_.-]*plex[A-Za-z0-9_.-]*', re.I)
PUBLIC = re.compile(r'''^(
    plex | plexs | plex's | plexamp(-style)? | plexkit(\.h)? | libplexkit(\.a)? | plexcli(\.m)? |
    ((app|clients|developer|www)\.)?plex\.tv | plex\.direct | com\.plexapp\.[a-z.]+ |
    x-plex(-[a-z-]+)? | .*multiplex.* | plex-(token|server-token|device-key|left\.txt) |
    plex_[a-z_]+ | plexwords(\.py)? |
    plex(server|client|token|account)[a-z]* | sonora-for-plex | .*complex.* |
    pk[a-z]+ | plexapp
)$''', re.I | re.X)

bad = []
for path in sys.argv[1:]:
    try:
        text = open(path, 'rb').read().decode('utf-8', 'replace')
    except IOError:
        continue
    for w in WORD.findall(text):
        w = w.strip('.-_')
        if w and not PUBLIC.match(w):
            bad.append(path)
            break
for p in bad:
    print(p)
sys.exit(1 if bad else 0)
