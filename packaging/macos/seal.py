"""Normalize the staged copy and sign its Mach-O files from the inside out."""
from stage import APP, CPY, ROOT, STDLIB, PY, SITE, run
import concurrent.futures
import mmap
import plistlib
import re
import shutil
import subprocess

def seal(path):
    subprocess.run(['lipo','-verify_arch','arm64',path],check=True)
    if path == APP/'Contents/MacOS/Transcriball':
        # codesign treats the main executable as the whole bundle.
        return
    if path.is_relative_to(SITE/'scipy'):
        info=subprocess.check_output(['otool','-arch','arm64','-l',path],text=True)
        for item in set(re.findall(r'path (/opt/homebrew/[^ ]+) \(offset',info)):
            run('install_name_tool','-delete_rpath',item,path)
    run('codesign','--force','--sign','-','--timestamp=none',path)
    run('codesign','--verify','--strict',path)

def main():
    for f in STDLIB.glob('_sysconfigdata*.py'):
        if str(CPY) not in f.read_text(): continue
        content=f.read_text().replace(str(CPY),'@TRANSCRIBALL_CPYTHON@')
        f.write_text(content+'\nimport sys as _sys\nbuild_time_vars = {k: v.replace("@TRANSCRIBALL_CPYTHON@", _sys.base_prefix) if isinstance(v,str) else v for k,v in build_time_vars.items()}\n')
    run('install_name_tool','-id','@rpath/libpython3.13.dylib',PY/'lib/libpython3.13.dylib')
    run('strip','-S',APP/'Contents/MacOS/Transcriball')
    for directory in SITE.glob('scipy/**/tests'):
        if directory.is_dir(): shutil.rmtree(directory)
    for f in SITE.glob('torch/bin/protoc*'): f.unlink()
    framework = APP/'Contents/Frameworks/Sparkle.framework'
    run('codesign','--verify','--deep','--strict',framework)
    entries=list(APP.rglob('*'))
    binaries=[]
    for file in entries:
        if file.is_symlink():
            if (not file.is_relative_to(framework) or file.readlink().is_absolute()
                    or not file.resolve(strict=True).is_relative_to(framework)):
                raise ValueError(file)
            continue
        mode=file.stat().st_mode
        permissions=0o755 if file.is_dir() or mode & 0o111 else 0o644
        if mode & 0o7777 != permissions: file.chmod(permissions)
        if not file.is_file(): continue
        if file.suffix.lower() in {'.sqlite','.sqlite3','.mp3','.wav','.flac','.m4a','.mp4','.aiff','.pyc'} or file.name in {'.DS_Store','session.json','transcript.json','transcript.txt'}:
            raise ValueError(file)
        with file.open('rb') as f:
            if f.read(4) in (b'\xcf\xfa\xed\xfe',b'\xca\xfe\xba\xbe',b'\xca\xfe\xba\xbf'):
                binaries.append(file)
            if not f.tell(): continue
            with mmap.mmap(f.fileno(),0,access=mmap.ACCESS_READ) as data:
                if data.find(str(ROOT.home()).encode()+b'/')>=0 or data.find(b'.tools/installer-python/')>=0:
                    raise ValueError('Local path in '+str(file))
    print('Mach-O arm64 inspection and ad hoc signing:',len(binaries),flush=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as pool:
        list(pool.map(seal,[p for p in binaries if not p.is_relative_to(framework)]))
    minimum=plistlib.loads((APP/'Contents/Info.plist').read_bytes())['LSMinimumSystemVersion']
    for i in range(0,len(binaries),24):
        info=subprocess.check_output(['otool','-arch','arm64','-l',*binaries[i:i+24]],text=True)
        for osver in re.findall(r'\bminos ([\d.]+)',info):
            if tuple(map(int,osver.split('.')[:2])) > tuple(map(int,minimum.split('.'))):
                raise ValueError('Review macOS minimum '+osver)
        for command in info.split('Load command '):
            if re.search(r'cmd LC_(LOAD_DYLIB|LOAD_WEAK_DYLIB|REEXPORT_DYLIB|RPATH)\b',command):
                name=re.search(r'\b(?:path|name) (.+) \(offset',command)
                if name and name[1] not in ('@loader_path','@executable_path') and not name[1].startswith(('/usr/lib/','/System/Library/','@loader_path/','@rpath/','@executable_path/')):
                    raise ValueError('External library or rpath '+name[1])
    run('codesign','--force','--sign','-','--timestamp=none',APP)
    run('codesign','--verify','--deep','--strict',APP)
    print('Ready:',APP)

if __name__=='__main__':
    main()
