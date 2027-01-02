"""A release waits for what its commit is still building, and for nothing else."""
import contextlib
import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
from unittest import mock
from urllib.error import HTTPError, URLError

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('prebuilt', ROOT / 'scripts/prebuilt.py')
prebuilt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(prebuilt)
RUN = 'https://github.com/o/r/actions/runs/1'
NAME = 'server-computer-runtime'


class Fetching(unittest.TestCase):
    def fetch(self, building, published, *wait):
        """Fetches with each look at the workflow and the registry answered in turn, and a clock only sleeping moves."""
        building, published = iter(building), iter(published)
        self.now, self.looks = 0, 0

        def answer(answers):
            value = next(answers)
            if isinstance(value, Exception):
                raise value
            return value

        def sleep(seconds):
            self.now += seconds

        def manifest(registry, reference):
            self.looks += 1
            return answer(published)

        out, err = io.StringIO(), io.StringIO()
        with tempfile.TemporaryDirectory() as folder, \
                mock.patch.object(prebuilt, 'run_building', lambda name: answer(building)), \
                mock.patch.object(prebuilt.Registry, '__init__', lambda self, name: setattr(self, 'repo', name)), \
                mock.patch.object(prebuilt.Registry, 'manifest', manifest), \
                mock.patch.object(prebuilt.time, 'monotonic', lambda: self.now), \
                mock.patch.object(prebuilt.time, 'sleep', sleep), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            status = prebuilt.main(['fetch', NAME, 'arm64', folder, *wait])
        return status, out.getvalue() + err.getvalue()

    def test_what_is_published_is_fetched_at_once(self):
        status, said = self.fetch([RUN], [{'layers': []}], '--wait', '120')
        self.assertEqual((status, self.now, self.looks), (0, 0, 1))
        self.assertNotIn('Waiting', said)

    def test_what_is_being_built_is_waited_for(self):
        status, said = self.fetch([RUN] * 4, [None, None, None, {'layers': []}], '--wait', '120')
        self.assertEqual((status, self.now, self.looks), (0, 180, 4))
        self.assertEqual(said.count(f'Waiting for {RUN}, at most 120 minutes.'), 1)

    def test_what_nothing_builds_fails_at_once(self):
        status, said = self.fetch([None], [None], '--wait', '120')
        self.assertEqual((status, self.now), (1, 0))
        self.assertIn('is not published: run the "Build Noodle Server Computer\'s runtime" workflow', said)

    def test_a_build_that_fails_ends_the_wait(self):
        status, _ = self.fetch([RUN, None], [None, None], '--wait', '120')
        self.assertEqual((status, self.now), (1, 60))

    def test_a_build_that_ends_while_it_looks_is_not_missed(self):
        status, _ = self.fetch([RUN, None], [None, {'layers': []}], '--wait', '120')
        self.assertEqual(status, 0)

    def test_the_wait_has_a_limit(self):
        status, said = self.fetch([RUN] * 99, [None] * 99, '--wait', '2')
        self.assertEqual((status, self.now), (1, 120))
        self.assertIn('Waited 2 minutes.', said)

    def test_a_passing_fault_does_not_end_the_wait_but_a_refusal_does(self):
        busy = HTTPError('u', 502, 'Bad Gateway', {}, None)
        status, _ = self.fetch([RUN, busy, URLError('reset'), RUN], [None, {'layers': []}], '--wait', '120')
        self.assertEqual((status, self.now), (0, 180))
        with self.assertRaises(HTTPError):
            self.fetch([HTTPError('u', 403, 'Forbidden', {}, None)], [None], '--wait', '120')
        with self.assertRaises(URLError):
            self.fetch([URLError('down')] * 99, [None] * 99, '--wait', '2')

    def test_without_wait_it_asks_for_no_run(self):
        status, _ = self.fetch([], [None])
        self.assertEqual((status, self.now), (1, 0))


class Runs(unittest.TestCase):
    def building(self, *runs):
        answer = io.BytesIO(prebuilt.json.dumps({'workflow_runs': [
            {'status': status, 'event': event, 'html_url': RUN} for status, event in runs]}).encode())
        with mock.patch.dict(prebuilt.os.environ, GITHUB_SHA='a' * 40, GITHUB_REPOSITORY='o/r', GH_TOKEN='t'), \
                mock.patch.object(prebuilt, 'urlopen', return_value=answer) as opened:
            found = prebuilt.run_building(NAME)
        self.assertEqual(opened.call_args.args[0].full_url, 'https://api.github.com/repos/o/r/actions/workflows/'
                         'server-computer-runtime.yml/runs?head_sha=' + 'a' * 40 + '&per_page=100')
        return found

    def test_only_a_run_at_work_that_publishes_counts(self):
        for status in ('queued', 'in_progress', 'waiting', 'pending'):
            self.assertEqual(self.building(('completed', 'push'), (status, 'push')), RUN)
        self.assertIsNone(self.building())
        self.assertIsNone(self.building(('completed', 'push')))
        self.assertIsNone(self.building(('in_progress', 'pull_request')))


if __name__ == '__main__':
    unittest.main()
