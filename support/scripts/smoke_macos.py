"""Exercise the macOS app over loopback with disposable profiles and real TLS."""
import json
import os
import pathlib
import plistlib
import shutil
import socket
import subprocess
import sys
import tempfile
import time

P = pathlib.Path
if len(sys.argv) != 2 or not __debug__:
    raise SystemExit('Usage: python3 smoke_macos.py LocalRelay.app')
source = P(sys.argv[1]).resolve()
assert (source / 'Contents/MacOS/LocalRelay').is_file()
sandbox = tempfile.TemporaryDirectory(prefix='relay-test-')
base = P(sandbox.name)
apps = [base / (n + '.app') for n in ['A', 'B', 'C']]
ports = []
socks = []
for app in apps:
    s = socket.socket()
    s.bind(('127.0.0.1', 0))
    ports.append(s.getsockname()[1])
    socks.append(s)

def directory(i):
    return apps[i] / 'Contents/MacOS'

def settings(i):
    return directory(i) / 'settings.json'

def read(i):
    return json.loads(settings(i).read_text())

def write(i, props):
    settings(i).write_text(json.dumps(props))

def downloads(i):
    return base / ('downloads' + str(i))
procs = []

def launch(i, *args):
    with open(base / (str(i) + '-' + str(len(procs)) + '.log'), 'wb') as log:
        proc = subprocess.Popen([str(directory(i) / 'LocalRelay'), *args, '--hidden'], stdout=log, stderr=log)
        procs.append(proc)
    return proc

def wait(f, desc):
    for n in range(120):
        try:
            if f():
                return
        except (KeyError, ValueError, OSError):
            pass
        time.sleep(0.2)
    raise RuntimeError(desc)

def ready(i):
    with socket.create_connection(('127.0.0.1', ports[i]), timeout=0.5):
        return True

def stop():
    for proc in procs:
        if proc.poll() is None:
            proc.terminate()
    for proc in procs:
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
    procs.clear()
try:
    for (i, app) in enumerate(apps):
        subprocess.run(['cp', '-cR', source, app], check=True)
        subprocess.run(['codesign', '-f', '--deep', '-s', '-', app], check=True, stderr=subprocess.DEVNULL)
        downloads(i).mkdir()
        write(i, {'flutter.ls_version': 4, 'flutter.ls_alias': 'test' + str(i), 'flutter.ls_port': ports[i], 'flutter.ls_network_whitelist': ['lo0'], 'flutter.ls_destination': str(downloads(i))})
        socks[i].close()
        launch(i)
        wait(lambda: ready(i), 'startup ' + str(i))
    print('3 isolated nodes started', flush=True)
    stop()
    fingerprints = [json.loads(read(i)['flutter.ls_security_context'])['certificateHash'] for i in range(3)]
    for i in range(3):
        cfg = read(i)
        cfg['flutter.ls_favorites'] = [json.dumps(dict(id=str(j), ip='127.0.0.1', port=ports[j], alias='test' + str(j), fingerprint=fingerprints[j], customAlias=True)) for j in range(3) if j != i]
        cfg['flutter.relay_routes'] = json.dumps(dict(primary='1' if i == 0 else '0', group=['1', '2'], ask=['0']))
        write(i, cfg)
    for i in (1, 2):
        launch(i)
        wait(lambda: ready(i), 'restart')
    sample = base / 'sample.bin'
    sample.write_bytes(os.urandom(100000))
    second = base / '测试文件.txt'
    second.write_bytes('LocalRelay'.encode())

    def send(mode, files, expected, warm=False):
        n = len(read(0).get('flutter.relay_sent', []))
        sender = launch(0, '--relay-' + mode, *map(str, files))
        wait(lambda: len(read(0).get('flutter.relay_sent', [])) > n, 'handoff ' + mode)
        summary = json.loads(read(0)['flutter.relay_sent'][0])['summary']
        print(mode, summary.splitlines()[0], flush=True)
        assert expected in summary
        row = json.loads(read(0)['flutter.relay_sent'][0])
        assert row['id'] and len(row['items']) == len(files)
        assert len(row['results']) == 1
        assert all(len(r['saved']) == len(files) for r in row['results'])
        if warm:
            assert sender.wait(timeout=5) == 0
        elif sender.poll() is None:
            sender.terminate()
            sender.wait(timeout=5)
    send('default', [sample], '发送成功')
    assert (downloads(1) / sample.name).read_bytes() == sample.read_bytes() and (not list(downloads(2).iterdir()))
    resident = launch(0)
    wait(lambda: ready(0), 'start resident sender')
    send('default', [sample, second], '发送成功', warm=True)
    for index in range(10):
        shot = base / f'burst-{index}.jpg'
        shot.write_bytes(os.urandom(150000))
        send('default', [shot], '发送成功', warm=True)
        assert (downloads(1) / shot.name).read_bytes() == shot.read_bytes()
    print('10 consecutive transfers PASS', flush=True)
    assert resident.poll() is None
    resident.terminate()
    resident.wait(timeout=5)
    i = 1
    assert (downloads(i) / second.name).read_bytes() == second.read_bytes()
    assert len([f for f in downloads(i).iterdir() if f.read_bytes() == sample.read_bytes()]) == 3 - i
    copies = []
    for i in range(2):
        extra = base / ('extra' + str(i)) / 'photo.jpg'
        extra.parent.mkdir(exist_ok=True)
        extra.write_bytes(os.urandom(900000))
        copies.append(extra)
    send('default', copies, '发送成功')
    assert {f.read_bytes() for f in downloads(1).glob('photo*.jpg')} == {f.read_bytes() for f in copies}
    assert not list(downloads(1).glob('*.part'))
    print('parallel duplicate files PASS')
    bundle = base / '工具.app'
    binary = bundle / 'Contents/MacOS/Runner'
    binary.parent.mkdir(parents=True)
    shutil.copy('/usr/bin/true', binary)
    with (bundle / 'Contents/Info.plist').open('wb') as stream:
        plistlib.dump(dict(CFBundleIdentifier='test.relay.sample', CFBundleExecutable='Runner', CFBundlePackageType='APPL'), stream)
    subprocess.run(['codesign', '-fs', '-', bundle], check=True, stderr=subprocess.DEVNULL)
    folder = base / '项目资料'
    folder.mkdir()
    (folder / '真实文件').write_text('data')
    (folder / '相对链接').symlink_to('真实文件')
    (folder / '外部链接').symlink_to(sample)
    send('default', [bundle, folder, sample], '发送成功')
    i = 1
    wait(lambda: len(json.loads(read(i)['flutter.relay_sent'][0])['items']) == 3, 'combined history')
    received = json.loads(read(i)['flutter.relay_sent'][0])
    assert received['incoming'] and received['results'][0]['saved'] == [True, True, True]
    target = base / ('unzip' + str(i))
    for item in (bundle,folder):
        archive = downloads(i) / (item.name + '.zip')
        subprocess.run(['ditto','-x','-k',archive,target],check=True)
    assert (target / folder.name / '相对链接').is_symlink()
    assert (target / folder.name / '外部链接').is_symlink()
    assert (target / folder.name / '真实文件').read_text() == 'data'
    assert os.access(target / binary.relative_to(base), os.X_OK)
    subprocess.run(['codesign','--verify','--strict',target / bundle.name],check=True)
    print('folder, signed app, ordinary file, reusable archives PASS')
    procs[1].terminate()
    procs[1].wait()
    assert not list(downloads(2).iterdir())
    procs[0].terminate()
    procs[0].wait()
    send('default', [sample], '发送失败')
    stop()
    cfg = read(1)
    cfg['flutter.ls_favorites'] = []
    write(1, cfg)
    before = set(downloads(1).iterdir())
    launch(1)
    wait(lambda: ready(1), 'restart-revoked')
    send('default', [second], '发送失败')
    assert set(downloads(1).iterdir()) == before
    print('delivery, duplicates, single recipient, offline, revoked PASS')
finally:
    stop()
    sandbox.cleanup()
