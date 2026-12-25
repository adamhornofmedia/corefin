#!/bin/zsh
# Zkontroluje, že každý text z kódu má překlad ve všech jazycích (Resources/*.lproj).
# Klíčem je český text. Seznam textů vypisuje přímo kompilátor.
set -e
cd "$(dirname "$0")"
D=.build/preklady; mkdir -p $D/texty
# Výpisy se ukládají podle jména souboru, stejné jméno ve dvou modulech by se přepsalo.
dup=$(find Sources -name '*.swift' -exec basename {} \; | sort | uniq -d)
[[ -z $dup ]] || { echo "Stejné jméno souboru ve dvou modulech: $dup"; exit 1 }
# Nezměněné soubory se znovu nepřekládají, jejich výpisy proto zůstávají. Pryč jdou jen výpisy smazaných souborů.
for t in $D/texty/*.stringsdata(N); do [[ -n $(find Sources -name "${t:t:r}.swift") ]] || rm "$t"; done
swift build --scratch-path $D/build -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$PWD/$D/texty" > $D/log.txt 2>&1 || { tail -30 $D/log.txt; exit 1 }
python3 - $D/texty <<'PY'
import glob, json, re, subprocess, sys
code = {e['key'] for f in glob.glob(sys.argv[1] + '/*.stringsdata') for t in json.load(open(f))['tables'].values() for e in t}
# Názvy, čísla a složeniny bez slov se nepřekládají.
same = {'Corefin', 'AirPlay', 'OK', 'Quick Connect', '%lld s'}
need = {k for k in code if re.search(r'[^\W\d_]', re.sub(r'%(\d+\$)?(lld|@|%)', '', k)) and k not in same and not re.fullmatch(r'\d+ Mb/s', k)}
spec = lambda s: sorted(re.findall(r'%(?:\d+\$)?(lld|@|%)', s))
bad = not need
for f in sorted(glob.glob('Resources/*.lproj/Localizable.strings')):
    t = json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', f]))
    for k in sorted(need - t.keys()): bad = True; print(f'{f}: chybí „{k}“')
    for k in sorted(t.keys() - code): bad = True; print(f'{f}: navíc „{k}“')
    for k, v in t.items():
        if spec(k) != spec(v): bad = True; print(f'{f}: jiné proměnné „{k}“ → „{v}“')
print('Překlady mají chyby.' if bad else f'Překlady jsou úplné ({len(need)} textů).')
sys.exit(bad)
PY
