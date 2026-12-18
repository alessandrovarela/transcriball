"""Verify the package contents and run its isolated speech worker."""
from pathlib import Path
import json, os, plistlib, shutil, subprocess, tempfile
import xml.etree.ElementTree as ET
from stage import EXPECTED, REVISION
from release import BASENAME, MAC, PACKAGE_VERSION, VERSION, check_bundle, render
from update_settings import update_settings
import hashlib

root=Path(__file__).resolve().parents[2]
package=root/'.build/installer'/f'{BASENAME}.pkg'
update=package.with_suffix('.zip')
assert package.is_file() and update.is_file()
subprocess.run(['shasum','-a','256','-c',update.name+'.sha256'],cwd=package.parent,check=True)
subprocess.run(['shasum','-a','256','-c',package.name+'.sha256'],cwd=package.parent,check=True)
with tempfile.TemporaryDirectory(prefix="Transcriball test ",dir='/private/tmp') as folder:
    base=Path(folder)
    expanded=base/'Extracted'
    subprocess.run(['pkgutil','--expand-full',package,expanded],check=True)
    dist=ET.parse(expanded/'Distribution')
    assert dist.findtext('title') == 'Transcriball ' + VERSION
    assert dist.find("pkg-ref[@id='app.transcriball.private.mac']").get('version') == PACKAGE_VERSION
    assert dist.find('options').attrib['hostArchitectures']=='arm64'
    assert dist.find('.//os-version').attrib['min']=='14.2'
    assert dist.find('background').get('file')=='Transcriball.png'
    parts=list(expanded.glob('*.pkg/PackageInfo'))
    model_id='app.transcriball.model.parakeet.'+REVISION
    ids={node.get('id') for node in dist.findall('choice/pkg-ref')}
    assert ids == {model_id, 'app.transcriball.private.mac'}
    assert len(parts)==2
    core=expanded/'TranscriballCore.pkg'
    model=expanded/'Parakeet.pkg'
    core_info=ET.parse(core/'PackageInfo').getroot()
    assert core_info.get('install-location')=='/Applications'
    assert core_info.get('version')==PACKAGE_VERSION
    meta=ET.parse(model/'PackageInfo').getroot()
    assert meta.get('identifier') == model_id
    location=Path('/Library/Application Support/Transcriball/Models/parakeet')/REVISION
    assert meta.get('install-location') == str(location)
    directory=base/location.relative_to('/')
    directory.parent.mkdir(parents=True)
    (model/'Payload').rename(directory)
    models=directory.parent.parent
    assert {f.name for f in directory.iterdir()} == set(EXPECTED)
    for name,digest in EXPECTED.items():
        path=directory/name
        assert path.is_file() and not path.is_symlink()
        with path.open('rb') as stream:
            assert hashlib.file_digest(stream,'sha256').hexdigest()==digest
    payload=core/'Payload'
    assert [x.name for x in payload.iterdir()]==['Transcriball.app']
    app=payload/'Transcriball.app'
    info=plistlib.loads((app/'Contents/Info.plist').read_bytes())
    check_bundle(info)
    assert info['TranscriballEmbeddedRuntime']
    assert info['LSMinimumSystemVersion']=='14.2'
    bundle_resources = app / 'Contents/Resources'
    for source in ('LICENSE', 'NOTICE', 'TRADEMARKS.md', 'THIRD_PARTY_NOTICES.md'):
        if (bundle_resources / Path(source).name).read_bytes() != (root / source).read_bytes():
            raise ValueError(f"Incorrect bundled document: {source}")
    assert (bundle_resources/'Notices.txt').read_bytes()==render(MAC/'Notices.txt')
    icon=bundle_resources/'Transcriball.icns'
    assert info['CFBundleIconFile']==icon.name
    assert icon.read_bytes()==(root/'apps/macos-manual/Resources/Transcriball.icns').read_bytes()
    iconset=base/'Transcriball.iconset'
    subprocess.run(['iconutil','-c','iconset','-o',iconset,icon],check=True)
    for size in (16,32,128,256,512):
        for scale in (1,2):
            suffix='@2x' if scale==2 else ''
            png=iconset/f'icon_{size}x{size}{suffix}.png'
            expected=(size*scale).to_bytes(4,'big')
            assert png.read_bytes()[16:24]==expected*2
    resources=expanded/'Resources'
    assert (resources/'Transcriball.png').read_bytes()==(MAC/'resources/Transcriball.png').read_bytes()
    for name in ('welcome.html','done.html'):
        assert (resources/name).read_bytes()==render(MAC/'resources'/name)
    assert info['TranscriballModelRevision']==REVISION
    assert info['SURequireSignedFeed'] and info['SURequireFeedBundleIdentifier'] and info['SUVerifyUpdateBeforeExtraction']
    assert info['SUEnableAutomaticChecks'] and not info['SUAllowsAutomaticUpdates'] and not info['SUAutomaticallyUpdate']
    assert {k:info[k] for k in ('SUFeedURL','SUPublicEDKey') if k in info} == update_settings(os.environ)
    framework = app/'Contents/Frameworks/Sparkle.framework'
    assert (framework/'Sparkle').is_file() and (bundle_resources/'Sparkle-LICENSE.txt').stat().st_size > 500
    for link in app.rglob('*'):
        if link.is_symlink():
            assert link.is_relative_to(framework) and not link.readlink().is_absolute()
            assert link.resolve(strict=True).is_relative_to(framework)
    def verify_separation(bundle):
        # Silero VAD is part of the speech segmenter. Only Parakeet is external.
        runtime=bundle/'Contents/Resources/Runtime'
        assert {p.name for p in (runtime/'models').iterdir()} == {'manifest.json'}
        silero=runtime/'python/lib/python3.13/site-packages/silero_vad/data/silero_vad_16k.safetensors'
        assert set(bundle.rglob('*.safetensors')) == {silero}
        assert silero.stat().st_size < 2_000_000
    verify_separation(app)
    manifest=json.loads((bundle_resources/'Runtime/models/manifest.json').read_text())['parakeet']
    assert manifest['external'] and manifest['revision']==REVISION and manifest['sha256']==EXPECTED
    assert update.stat().st_size < package.stat().st_size
    extracted=base/'Sparkle archive'
    subprocess.run(['ditto','-x','-k',update,extracted],check=True)
    assert [item.name for item in extracted.iterdir()]==['Transcriball.app']
    replacement=extracted/'Transcriball.app'
    check_bundle(plistlib.loads((replacement/'Contents/Info.plist').read_bytes()))
    def cdhash(bundle):
        subprocess.run(['codesign','--verify','--deep','--strict',bundle],check=True)
        data=subprocess.check_output(['codesign','-dv','--verbose=4',bundle],stderr=subprocess.STDOUT,text=True)
        return next(line for line in data.splitlines() if line.startswith('CDHash='))
    assert cdhash(app)==cdhash(replacement)
    verify_separation(replacement)
    binary=app/'Contents/MacOS/Transcriball'
    assert list(binary.parent.iterdir()) == [binary], 'Unexpected helper in the app bundle'
    subprocess.run(['codesign','--verify','--deep','--strict',app],check=True)
    home=base/'Fresh User'
    home.mkdir()
    env={'HOME':str(home),'PATH':'/usr/bin:/bin','TMPDIR':str(base)+'/', 'PYTHONPATH':'/nonexistent'}
    assert binary.is_file() and b'--manual-replay' not in binary.read_bytes()
    runtime=app/'Contents/Resources/Runtime'
    python=runtime/'python/bin/python3.13'
    sound=base/'sample.wav'
    env.update(HF_HUB_OFFLINE='1', HF_HUB_DISABLE_TELEMETRY='1', TRANSFORMERS_OFFLINE='1')
    subprocess.run([python,'-I','-B',root/'tests/speech.py',sound],env=env,cwd=base,check=True)
    request=dict(protocol=1,type='transcribe',source='replay',id='check',audio=str(sound))
    # Exercise the full installer and the replacement app with the very same model.
    def worker(bundle):
        runtime=bundle/'Contents/Resources/Runtime'
        return [runtime/'python/bin/python3.13','-I','-B',runtime/'worker/inference_worker.py',
                '--audio-root',base,'--models-directory',models]
    for bundle in (app, replacement):
        proc=subprocess.run(worker(bundle),input=json.dumps(request)+'\n',text=True,
            capture_output=True,cwd=base,env=env,timeout=300)
        if proc.returncode:
            raise RuntimeError(proc.stderr[-2000:] or proc.stdout[:300])
        messages=[json.loads(line) for line in proc.stdout.splitlines()]
        assert messages[0]['type']=='ready' and messages[0]['revision']==REVISION
        result=next(message for message in messages if message['type']=='result')
        text=result['text'].lower()
        assert 'english' in text and 'português' in text
        subprocess.run(['codesign','--verify','--deep','--strict',bundle],check=True)
    # Only mutate the temporary copy extracted from the offline installer.
    config=directory/'config.json'
    original=config.read_bytes()
    for missing in (True,False):
        if missing: config.unlink()
        else: config.write_bytes(b'x'+original[1:])
        proc=subprocess.run(worker(replacement),input='',text=True,capture_output=True,cwd=base,env=env,timeout=30)
        assert proc.returncode==2 and json.loads(proc.stdout)['code']=='invalid-model'
    config.write_bytes(original)
    report=dict(package=package.name, size=package.stat().st_size, updateSize=update.stat().st_size,
        worker=messages[0], bilingualReplay=True, reusedModel=True, invalidModelRejected=True,
        feedConfigured='SUFeedURL' in info)
    print(json.dumps(report,indent=2))
    (root/'.build/validation/installer-verified.json').write_text(json.dumps(report,indent=2)+'\n')
