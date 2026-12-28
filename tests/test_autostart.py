"""验证升级保留登录配置，自启每次读取新端口。"""
from pathlib import Path
import os
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
INSTALL = (ROOT / 'install.sh').read_text()
CODE = INSTALL.split("python3 - <<'PY'\n", 1)[1].split('\nPY\n', 1)[0]


class AutostartTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.profile = self.root / '.bash_profile'
        self.addCleanup(self.tmp.cleanup)

    def install_hook(self):
        exec(compile(CODE.replace('/root', str(self.root)), 'installer-hook', 'exec'), {})

    def test_upgrade_preserves_user_profile_and_is_idempotent(self):
        self.profile.write_text('export USER_SETTING=keep\n# altare-stack autostart\n'
                                'if ! ss -tln | grep -q ":30508 "; then\n'
                                '  nohup bash /root/start.sh >>old.log 2>&1 &\nfi\n'
                                'export AFTER_HOOK=also_keep\n')
        self.profile.write_text(self.profile.read_text().replace('/root', str(self.root)))
        self.install_hook()
        first = self.profile.read_text()
        self.install_hook()
        self.assertEqual(first, self.profile.read_text())
        self.assertIn('export USER_SETTING=keep', first)
        self.assertIn('export AFTER_HOOK=also_keep', first)
        self.assertNotIn(':30508', first)
        self.assertEqual(first.count('# BEGIN altare-stack autostart'), 1)

    def test_runtime_reads_changed_web_port(self):
        bindir = self.root / 'bin'
        bindir.mkdir()
        ss = bindir / 'ss'
        ss.write_text('#!/bin/bash\nprintf "%s\\n" "$*" > "' + str(self.root / 'ss-args') + '"\n')
        ss.chmod(0o755)
        (self.root / 'start.sh').write_text('. "' + str(self.root / '.env') + '"\n'
                                         'printf "%s\\n" "$WEB_PORT" > "' + str(self.root / 'started-port') + '"\n')
        self.install_hook()
        env = dict(os.environ, PATH=str(bindir) + ':' + os.environ['PATH'])
        for port in ['29367', '30456']:
            (self.root / '.env').write_text('WEB_PORT=' + port + '\n')
            (self.root / 'started-port').unlink(missing_ok=True)
            subprocess.run(['bash', str(self.profile)], env=env, check=True, timeout=5)
            for _ in range(100):
                if (self.root / 'started-port').exists():
                    break
                time.sleep(0.01)
            self.assertEqual((self.root / 'started-port').read_text().strip(), port)
            self.assertIn('sport = :' + port, (self.root / 'ss-args').read_text())


if __name__ == '__main__':
    unittest.main()
