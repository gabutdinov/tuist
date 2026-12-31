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
            dependencies: [.external(name: "AppAuthCore")]
        ),
    ]
)
S
cat > Tuist/Package.swift <<'S'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "App",
    dependencies: [.package(url: "https://github.com/openid/AppAuth-iOS.git", exact: "3.1.0")]
)
S
cat > Sources/App.swift <<'S'
import AppAuthCore
import SwiftUI
@main struct MainApp: App {
    var body: some Scene { WindowGroup { Text("\(OIDAuthorizationRequest.self)") } }
}
S
"$tuist" install > install.log 2>&1 || { tail -40 install.log; exit 1; }
"$tuist" generate --no-open > generate.log 2>&1 || { tail -40 generate.log; exit 1; }
proj="$(find . -name project.pbxproj -path '*AppAuth*' | head -1)"
echo "[$label] project: $proj"
echo "[$label] 'Recovered References' lines in project.pbxproj: $(grep -c 'Recovered References' "$proj" || true)"
python3 - "$proj" <<'P'
import sys,json,subprocess
o=json.loads(subprocess.check_output(['plutil','-convert','json','-o','-',sys.argv[1]]))['objects']
held={c for v in o.values() for c in v.get('children',[])}
used={v.get('fileRef') for v in o.values() if v['isa']=='PBXBuildFile'}
u=[o[r].get('path') for r in used if r in o and o[r]['isa']=='PBXFileReference' and r not in held]
print('  source references outside any group:',len(u),u[:2])
P
data=dd/Build/Intermediates.noindex/XCBuildData
for i in 1 2 3; do
  xcodebuild build -workspace App.xcworkspace -scheme App -destination 'platform=macOS' -derivedDataPath dd \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" > "build$i.log" 2>&1 || { tail -40 "build$i.log"; exit 1; }
  echo "[$label] build $i: build descriptions=$(find $data -maxdepth 1 -name '*.xcbuilddata' | wc -l | tr -d ' ')" \
    "AppAuth PIFs=$(grep -l 'AppAuth' $data/PIFCache/project/* | wc -l | tr -d ' ')" \
    "ProcessInfoPlistFile=$(grep -c '^ProcessInfoPlistFile' "build$i.log" || true)" \
    "CompileC=$(grep -c '^CompileC' "build$i.log" || true)"
done
echo "[$label] PIF cache:"; ls $data/PIFCache/project
echo "[$label] differences between AppAuth PIFs:"
python3 - "$data/PIFCache/project" <<'P'
import sys,glob,json,itertools
fs=[f for f in sorted(glob.glob(sys.argv[1]+'/*')) if 'AppAuth' in open(f,errors='replace').read()]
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
