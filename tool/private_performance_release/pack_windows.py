import os, struct, tempfile, zipfile, hashlib
from pathlib import Path
from xml.etree import ElementTree as ET
root=Path('build/windows/x64/runner/Release')
temp=Path(os.environ['RUNNER_TEMP'])
num=os.environ['BUILD_NUM']
name=f'Dentshine-Windows-x64-Release-1.0.{num}'
exe=root/'dental_clinic_flutter.exe'
def pe_x64(path):
    with path.open('rb') as f:
        assert f.read(2)==b'MZ', path.name
        f.seek(60); off=struct.unpack('<I',f.read(4))[0]
        f.seek(off); assert f.read(4)==b'PE\x00\x00', path.name
        assert struct.unpack('<H',f.read(2))[0]==0x8664, path.name
pe_x64(exe); pe_x64(root/'flutter_windows.dll')
assert (root/'data/app.so').stat().st_size>0
assert (root/'data/icudtl.dat').stat().st_size>0
assert (root/'data/flutter_assets').is_dir()
files=[p for p in root.rglob('*') if p.is_file() and p.suffix.lower() not in ('.msix','.pdb','.pfx','.pem','.cer')]
assert any(p.suffix.lower()=='.dll' and 'sqlcipher' in p.name.lower() for p in files) or any(p.suffix.lower()=='.dll' and 'sqlite' in p.name.lower() for p in files), 'Required native database library missing'
with tempfile.TemporaryDirectory(dir=temp) as td:
    d=Path(td)
    portable=d/(name+'-portable.zip')
    with zipfile.ZipFile(portable,'w',zipfile.ZIP_DEFLATED,compresslevel=6) as z:
        for p in files: z.write(p,p.relative_to(root))
    with zipfile.ZipFile(portable) as z: assert z.testzip() is None
    symbols=d/(name+'-symbols.zip')
    with zipfile.ZipFile(symbols,'w',zipfile.ZIP_DEFLATED,compresslevel=6) as z:
        for p in Path('build/symbols').rglob('*'):
            if p.is_file(): z.write(p,p.relative_to('build/symbols'))
    signed=os.environ.get('SIGNED_MSIX')=='true'
    with zipfile.ZipFile(temp/'clinic-windows-private.zip','w',zipfile.ZIP_STORED) as out:
        out.write(portable,portable.name); out.write(symbols,symbols.name)
        if signed:
            packages=list(root.glob('*.msix'))
            assert len(packages)==1
            with zipfile.ZipFile(packages[0]) as z:
                assert 'AppxSignature.p7x' in z.namelist()
                manifest=ET.fromstring(z.read('AppxManifest.xml'))
                identity=next(x for x in manifest if x.tag.endswith('}Identity'))
                assert identity.attrib['Name']=='com.dental.clinic' and identity.attrib['ProcessorArchitecture']=='x64'
                assert identity.attrib['Version']==f'1.0.{num}.0'
            out.write(packages[0],name+'-signed.msix')
    print(f'Portable runtime: {len(files)} files; x64 PE, engine, Dart AOT and database DLL verified; signed MSIX={signed}.')
