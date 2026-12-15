from pathlib import Path
import contextlib
import io
import runpy
import unittest


DIR = Path(__file__).resolve().parent
unbilled = runpy.run_path(str(DIR / "unbilled.py"))["unbilled"]
activity = runpy.run_path(str(DIR / "activity.py"))["activity"]


class Response:
    def __init__(self, data):
        self.data = data
        self.ok = data is not None
        self.status_code = 200 if self.ok else 403

    def json(self):
        return self.data


class Session:
    def __init__(self, *pages):
        self.pages = iter(pages)

    def get(self, url, params, timeout):
        token, data = next(self.pages)
        if params.get('pageToken') != token:
            raise AssertionError('wrong continuation')
        return Response(data)


class ProjectCheck(unittest.TestCase):
    def test_first_daily_test_requires_positive_history_and_no_recent_activity(self):
        check = runpy.run_path(str(DIR / 'activity.py'))['require_unused']
        for counts in [(0, 0, 0), (1, 1, 0), (9, 0, 1)]:
            with self.assertRaises(SystemExit):
                check(*counts)
        with contextlib.redirect_stdout(io.StringIO()):
            check(14, 0, 0)

    def test_billing_requires_explicit_false_and_matching_project(self):
        ok = {'projectId': 'sample', 'billingEnabled': False}
        self.assertTrue(unbilled(ok, 'sample'))
        for changed in ({'projectId': 'other'}, {'billingAccountName': 'linked'},
                        {'billingEnabled': 'false'}, {'billingEnabled': 0},
                        {'billingEnabled': None}, {'billingEnabled': True}):
            self.assertFalse(unbilled({**ok, **changed}, 'sample'))
        for incomplete in (None, {}, {'projectId': 'sample'}, []):
            self.assertFalse(unbilled(incomplete, 'sample'))

    def test_activity_reads_every_page_and_discloses_no_identifiers(self):
        history = {'historyId': 'no-print'}
        recent = {'state': 'complete', 'completionTime': {'seconds': '999999'}}
        past = {'state': 'COMPLETE', 'completionTime': {'seconds': '1'}}
        s = Session(
            (None, {'histories': [history], 'nextPageToken': 'h2'}),
            (None, {'executions': [past], 'nextPageToken': 'e2'}),
            ('e2', {'executions': [recent]}),
            ('h2', {'histories': [history]}),
            (None, {'executions': [{'state': 'inProgress'}]}))
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(activity(s, 'private-project', 1000000), (3, 1, 1))
        self.assertNotIn('no-print', out.getvalue())
        self.assertNotIn('private-project', out.getvalue())

    def test_missing_page_or_timestamp_is_not_zero_usage(self):
        with self.assertRaises(RuntimeError):
            activity(Session((None, None)), 'sample', 1000000)
        with self.assertRaises(KeyError):
            activity(Session((None, {'histories': [{'historyId': 'a'}]}),
                             (None, {'executions': [{'state': 'complete'}]})), 'sample', 1000000)


if __name__ == '__main__':
    unittest.main()
