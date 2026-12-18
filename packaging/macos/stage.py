"""Prepare a private, offline Apple Silicon app. Never use a live .app as staging."""
from pathlib import Path
from update_settings import update_settings
from release import check_bundle
import hashlib
import json
import os
import plistlib
import shutil
import subprocess
import urllib.request

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / '.build/installer-base'
APP = BUILD / 'Transcriball.app'
RES = APP / 'Contents/Resources'
RUNTIME = RES / 'Runtime'
PY = RUNTIME / 'python'
STDLIB = PY / 'lib/python3.13'
SITE = STDLIB / 'site-packages'
CPY = (ROOT / '.tools/installer-python/cpython-3.13.12-macos-aarch64-none').resolve()
WHEELS = ROOT / '.tools/mlx-macos14'
MLX = {
    'mlx==0.32.5': ('mlx-0.32.5-cp313-cp313-macosx_14_0_arm64.whl',
                    '4e073e8a5668bb957dbee82a571e7c8379bcd75f0a24a986228d661ab90bcd05'),
    'mlx-metal==0.32.5': ('mlx_metal-0.32.5-py3-none-macosx_14_0_arm64.whl',
                          'c662c3543b9c5da2cbe121269cdf099d14447a48dac2d4d3e96965df3629c787')
}
MODEL = ROOT / 'models/parakeet'
REVISION = 'ed2b7e8c15f9aaa0b5772e2efb986255eaef7e15'
EXPECTED = {
    'README.md': '724e3ba46903986ff6caeb8fddb7495c06b5a7a8d908f11e43cc0a7e136b5e23',
    'config.json': 'f320f1292511f34ec47f513755fe20fd01dbfc09a925d42730e66059a6e1ef4c',
    'model.safetensors': '05e01c7f396c298cf7d23f61da7b504adeab698f0aaeafd9c82d198625464592',
    'vocab.txt': '3cde1409fd78783a79b29ed4d32da57c746993856f7c8263bcb905d2e5839db7',
    'tokenizer.model': 'eacec2b0a77f336d4a2ca4a25a7047575d3c2b74de47e997f4c205126ed3135e'
}

def run(*args):
    subprocess.run(args, check=True)

def mlx_wheels():
    WHEELS.mkdir(exist_ok=True)
    for pin, (name, sha) in MLX.items():
        path = WHEELS / name
        if not path.exists():
            project, version = pin.split('==')
            with urllib.request.urlopen(f'https://pypi.org/pypi/{project}/{version}/json', timeout=20) as response:
                files = json.load(response)['urls']
            url = next(item['url'] for item in files if item['filename'] == name
                       and item['url'].startswith('https://files.pythonhosted.org/')
                       and item['digests']['sha256'] == sha)
            with urllib.request.urlopen(url, timeout=60) as response:
                data = response.read()
            if hashlib.sha256(data).hexdigest() != sha: raise ValueError(name)
            path.write_bytes(data)
        with path.open('rb') as f:
            if hashlib.file_digest(f,'sha256').hexdigest() != sha: raise ValueError(name)
        yield path

def prepare():
    os.chdir(ROOT)
    if not (APP/'Contents/MacOS/Transcriball').is_file() or RUNTIME.exists():
        raise RuntimeError('Rebuild in a clean .build/installer-base directory')
    info = APP / 'Contents/Info.plist'
    meta = plistlib.loads(info.read_bytes())
    check_bundle(meta)
    meta.update(TranscriballEmbeddedRuntime=True, LSMinimumSystemVersion='14.2',
                TranscriballModelRevision=REVISION, **update_settings(os.environ))
    info.write_bytes(plistlib.dumps(meta))
    (PY/'bin').mkdir(parents=True)
    shutil.copy(CPY/'bin/python3.13', PY/'bin')
    (PY/'lib').mkdir()
    shutil.copy(CPY/'lib/libpython3.13.dylib', PY/'lib')
    shutil.copytree(CPY/'lib/python3.13', STDLIB, copy_function=shutil.copy,
        ignore=shutil.ignore_patterns('site-packages','__pycache__','*.pyc','*.a','test','idlelib','tkinter',
                                      '_tkinter*.so','ensurepip','turtledemo','config-*-darwin'))
    # Reinstall exactly the pinned wheels, never copy the developer venv.
    selected = (ROOT/'engine/requirements.txt').read_text().splitlines()
    if not all('==' in x and not any(c in x for c in '@/ ') for x in selected):
        raise ValueError('Only pinned wheel names are allowed')
    (RUNTIME/'dependencies.txt').write_text('\n'.join(selected)+'\n')
    # Explicit artifacts prevent uv from selecting macOS 26 builds on the host.
    if not MLX.keys() <= set(selected): raise ValueError('Review the pinned MLX wheels')
    install = [x for x in selected if x not in MLX]
    install.extend(mlx_wheels())
    run('uv','--cache-dir','.tools/uv-cache','pip','install','--no-deps',
        '--only-binary',':all:','--link-mode','copy','--python',CPY/'bin/python3.13',
        '--target',SITE,*install)
    (SITE/'.lock').unlink(missing_ok=True)
    for sub in ('bin','share','include'):
        if (SITE/sub).is_dir(): shutil.rmtree(SITE/sub)
    for name in ('uv_cache.json','direct_url.json'):
        for f in SITE.glob('*.dist-info/'+name): f.unlink()
    (RUNTIME/'worker').mkdir()
    for name in ('inference_worker.py','segmentation.py','audio_conditioning.py','model_store.py'):
        shutil.copyfile(ROOT/'engine'/name, RUNTIME/'worker'/name)
    (RUNTIME/'models').mkdir()
    target = ROOT/'.build/installer-model'/REVISION
    target.mkdir(parents=True)
    for name, digest in EXPECTED.items():
        if (MODEL/name).is_symlink(): raise ValueError(name)
        shutil.copyfile(MODEL/name,target/name)
        (target/name).chmod(0o644)
        with (target/name).open('rb') as f:
            if hashlib.file_digest(f,'sha256').hexdigest()!=digest: raise ValueError(name)
    manifest = dict(repository='mlx-community/parakeet-tdt-0.6b-v3', revision=REVISION,
                    path='parakeet',sha256=EXPECTED,external=True)
    (RUNTIME/'models/manifest.json').write_text(json.dumps({'parakeet':manifest},indent=2))
    print('Staged',APP,flush=True)

if __name__ == '__main__':
    prepare()
