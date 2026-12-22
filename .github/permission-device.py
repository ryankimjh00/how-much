from pathlib import Path
import re, subprocess, time
from xml.etree import ElementTree

out = Path('permission-evidence')
out.mkdir(exist_ok=True)

def adb(*args, binary=False):
    return subprocess.check_output(['adb', *args], text=not binary, timeout=35)

def hierarchy():
    adb('shell', 'uiautomator', 'dump', '/sdcard/window.xml')
    return ElementTree.fromstring(adb('exec-out', 'cat', '/sdcard/window.xml'))

def wait_for(needle, timeout=50, exact=False):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            tree = hierarchy()
            for node in tree.iter('node'):
                values = [node.get(key, '') for key in ('text', 'content-desc', 'resource-id')]
                if (needle in values) if exact else any(needle in value for value in values):
                    return node
        except (subprocess.SubprocessError, ElementTree.ParseError):
            pass
        time.sleep(1)
    (out / 'last-hierarchy.txt').write_text(adb('exec-out', 'cat', '/sdcard/window.xml'))
    raise RuntimeError(f'화면에서 {needle!r}을 찾을 수 없음')

def tap(node):
    x1, y1, x2, y2 = map(int, re.findall(r'\d+', node.get('bounds')))
    adb('shell', 'input', 'tap', str((x1+x2)//2), str((y1+y2)//2))

def capture(name):
    time.sleep(1)
    (out / name).write_bytes(adb('exec-out', 'screencap', '-p', binary=True))
    print(f'Captured {name}', flush=True)

try:
    adb('install', '-r', 'app/build/app/outputs/flutter-apk/app-debug.apk')
    # 앱 실행을 가리는 에뮬레이터 초기 런처 ANR을 정리한다.
    adb('shell', 'wm', 'dismiss-keyguard')
    adb('shell', 'am', 'force-stop', 'com.google.android.apps.nexuslauncher')
    adb('shell', 'am', 'force-stop', 'com.android.launcher3')
    adb('shell', 'am', 'start', '-W', '-n', 'com.todayone.todo/.MainActivity')
    try:
        home = wait_for('손글씨 메모도 찍어서 추가해요', timeout=40)
    except RuntimeError:
        tree = hierarchy()
        close = next((node for node in tree.iter('node') if node.get('text') == 'Close app'), None)
        if close is not None:
            tap(close)
        adb('shell', 'am', 'force-stop', 'com.todayone.todo')
        adb('shell', 'am', 'start', '-W', '-n', 'com.todayone.todo/.MainActivity')
        home = wait_for('손글씨 메모도 찍어서 추가해요', timeout=80)
    tap(home)
    tap(wait_for('permission_deny_button'))
    wait_for('카메라 권한이 필요해요')
    time.sleep(3)
    denied = adb('shell', 'dumpsys', 'package', 'com.todayone.todo')
    assert re.search(r'android.permission.CAMERA: granted=false', denied), 'Camera permission is not denied'
    capture('06_camera_permission_denied.png')
    # 실제 캡처에서 확인한 1080x2400 화면 하단 왼쪽 앨범 버튼.
    adb('shell', 'input', 'tap', '216', '2160')
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        top_activity = adb('shell', 'dumpsys', 'activity', 'activities')
        (out / 'album-activity.txt').write_text(top_activity)
        if re.search(r'(?:mResumedActivity|topResumedActivity|ResumedActivity).*?(?:photopicker|providers\.media|documentsui)', top_activity, re.I):
            break
        time.sleep(1)
    else:
        raise RuntimeError('Native album picker did not open')
    capture('07_album_after_denial.png')
    adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
    wait_for('카메라 권한이 필요해요')
    # 같은 화면의 하단 오른쪽 직접 입력 버튼.
    adb('shell', 'input', 'tap', '864', '2160')
    wait_for('메모 확인')
    capture('08_manual_after_denial.png')
    adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
    wait_for('카메라 권한이 필요해요')
    print('권한 거부 유지, 앨범 실행, 직접 입력 실행, 복귀 통과', flush=True)
except Exception:
    capture('failure.png')
    raise
