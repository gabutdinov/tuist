#!/bin/bash
# Usage: check-incremental-build.sh <label> <tuist binary>
set -euo pipefail
label="$1"; tuist="$2"
dir="$RUNNER_TEMP/fixture-$label"; rm -rf "$dir"; mkdir -p "$dir/Sources" "$dir/Tuist"; cd "$dir"
echo 'import ProjectDescription
let tuist = Tuist()' > Tuist.swift
cat > Project.swift <<'S'
import ProjectDescription
let project = Project(
    name: "App",
    targets: [
        .target(
            name: "App", destinations: .macOS, product: .app, bundleId: "dev.example.App",
            deploymentTargets: .macOS("14.0"), infoPlist: .default, sources: ["Sources/**"],
            dependencies: [.external(name: "nanopb")]
        ),
    ]
)
S
cat > Tuist/Package.swift <<'S'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "App",
    dependencies: [.package(url: "https://github.com/firebase/nanopb.git", exact: "2.30910.0")]
)
S
cat > Sources/App.swift <<'S'
import nanopb
import SwiftUI
@main struct MainApp: App {
    var body: some Scene { WindowGroup { Text("\(MemoryLayout<pb_istream_t>.size)") } }
}
S
"$tuist" install > install.log 2>&1 || { tail -40 install.log; exit 1; }
"$tuist" generate --no-open > generate.log 2>&1 || { tail -40 generate.log; exit 1; }
proj="$(find . -name project.pbxproj -path '*nanopb*' | head -1)"
echo "[$label] project: $proj"
echo "[$label] 'Recovered References' lines in project.pbxproj: $(grep -c 'Recovered References' "$proj" || true)"
data=dd/Build/Intermediates.noindex/XCBuildData
for i in 1 2 3; do
  xcodebuild build -workspace App.xcworkspace -scheme App -destination 'platform=macOS' -derivedDataPath dd \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" > "build$i.log" 2>&1 || { tail -40 "build$i.log"; exit 1; }
  echo "[$label] build $i: build descriptions=$(find $data -maxdepth 1 -name '*.xcbuilddata' | wc -l | tr -d ' ')" \
    "nanopb PIFs=$(grep -l 'nanopb' $data/PIFCache/project/* | wc -l | tr -d ' ')" \
    "ProcessInfoPlistFile=$(grep -c '^ProcessInfoPlistFile' "build$i.log" || true)" \
    "CompileC=$(grep -c '^CompileC' "build$i.log" || true)"
done
echo "[$label] PIF cache:"; ls $data/PIFCache/project
echo "[$label] differences between nanopb PIFs:"
python3 - "$data/PIFCache/project" <<'P'
import sys,glob,json,itertools
fs=[f for f in sorted(glob.glob(sys.argv[1]+'/*')) if 'nanopb' in open(f,errors='replace').read()]
def flat(o,p=''):
    if isinstance(o,dict):
        for k,v in o.items(): yield from flat(v,p+'/'+k)
    elif isinstance(o,list):
        for i,v in enumerate(o): yield from flat(v,p+f'/{i}')
    else: yield p,o
def load(f): return dict(flat(json.load(open(f))))
by={}
for f in fs:
    d=load(f); by.setdefault(d.get('/projectName') or d.get('/path') or '?',[]).append(d)
for n,ds in by.items():
    print(' ',n,'versions:',len(ds))
    for a,b in itertools.combinations(ds[:2],2):
        for k in sorted(set(a)|set(b)):
            if a.get(k)!=b.get(k): print('    ',k,a.get(k),'->',b.get(k))
P
echo "[$label] tasks run in build 3:"; grep -oE '^(ProcessInfoPlistFile|Ld|CpResource|CompileC|SwiftCompile|Libtool|CreateBuildDescription|CodeSign)' build3.log | sort | uniq -c || true
