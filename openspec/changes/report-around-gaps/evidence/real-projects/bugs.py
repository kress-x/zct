# Says whether zct still names each of the 13 crashes and 4 leaks of the
# trial. usage: bugs.py <folder of outputs> <label>, for <project>.<label>.out
# made by `zct check` with '//@ check' put on top of each file.
import re, sys

CRASHES = [
    ('http.zig', 'request.zig', 483, r'pos \+ 1 < fields\.len'),
    ('http.zig', 'request.zig', 470, r'value_start <= value_end'),
    ('websocket.zig', 'handshake.zig', 114, r'separator \+ 1 <= request_line\.len - 9'),
    ('libvaxis', 'Parser.zig', 1142, r'sequence\.len >= 4|4 <= sequence\.len'),
    ('libvaxis', 'Parser.zig', 1273, r'delim_idx \+ 1 <= sequence\.len - 2'),
    ('libvaxis', 'Parser.zig', 1389, r'full_input\[4\] - 32 >= 0'),
    ('zigimg', 'pcx.zig', 393, r'>= 0'),
    ('zigimg', 'netpbm.zig', 165, r'max_value != 0'),
    ('zigimg', 'netpbm.zig', 224, r'max_value != 0'),
    ('zigimg', 'tga.zig', 1083, r'<= 65535'),
    ('zigimg', 'tga.zig', 1086, r'data_index < data\.palette\.len'),
    ('zigimg', 'gif.zig', 341, r'1 <= application_info\.data\.len'),
    ('zigimg', 'gif.zig', 552, r'sub_data_size \+ 1 <= 255'),
]
LEAKS = [
    ('websocket.zig', 'buffer.zig', None, r'leak'),
    ('zigimg', 'Image.zig', None, r'leak'),
    ('zigimg', 'netpbm.zig|pam.zig', None, r'leak'),
]
folder, label = sys.argv[1:3]
for kind, bugs in ('crash', CRASHES), ('leak', LEAKS):
    for project, file, line, text in bugs:
        found = []
        for l in open(f'{folder}/{project}.{label}.out', errors='replace'):
            m = re.match(r'(\S+?):(\d+):(\d+): error: (.*)', l)
            if not m or not re.search(rf'(^|/)({file})$', m[1]) or not re.search(text, m[4]): continue
            if line is None or abs(int(m[2]) - 1 - line) <= 1: found.append(f'{m[1]}:{int(m[2]) - 1}: {m[4]}')
        print('found ' if found else 'GONE  ', kind, project, file, line or '')
        for f in found: print('        ', f)
