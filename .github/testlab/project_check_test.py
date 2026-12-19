from pathlib import Path
import contextlib
import io
import runpy
import unittest


DIR = Path(__file__).resolve().parent
unbilled = runpy.run_path(str(DIR / "unbilled.py"))["unbilled"]
history = runpy.run_path(str(DIR / "activity.py"))
activity = history["activity"]
require_free = history["require_free"]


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
        self.urls = []

    def get(self, url, params, timeout):
        self.urls.append(url)
        token, data = next(self.pages)
        if params.get('pageToken') != token:
            raise AssertionError('wrong continuation')
        return Response(data)


class FreePreview(unittest.TestCase):
    now = 1_000_000 * 10**9
    histories = {'histories': [{'historyId': 'private/history'}]}
    execution = {'executionId': 'private/run', 'state': 'complete', 'completionTime': {'seconds': '999999'}}
    step = {'stepId': 'private-step', 'state': 'COMPLETE', 'completionTime': {'seconds': '999998'},
            'testExecutionStep': {}, 'deviceUsageDuration': {'seconds': '360'}}

    def check_history(self, *pages):
        session = Session(*pages)
        with contextlib.redirect_stdout(io.StringIO()) as output:
            require_free(session, 'private-project', self.now)
        self.assertNotIn('private', output.getvalue())
        self.assertIsNone(next(session.pages, None))
        return session.urls, output.getvalue()

    def test_all_pages_and_per_step_rounding(self):
        past = dict(self.execution, executionId='past', completionTime={'seconds': '827199'})
        boundary = dict(self.execution, completionTime={'seconds': '827200'})
        first = dict(self.step, completionTime=boundary['completionTime'],
                     deviceUsageDuration={'seconds': '300', 'nanos': 1})
        urls, output = self.check_history(
            (None, dict(self.histories, nextPageToken='h2')),
            (None, {'executions': [past], 'nextPageToken': 'e2'}),
            ('e2', {'executions': [boundary]}),
            (None, {'steps': [first]}),
            ('h2', {'histories': [{'historyId': 'second'}]}),
            (None, {'executions': [self.execution]}),
            (None, {'steps': [self.step]}))
        self.assertIn('2 single-device tests, 12 rounded device minutes', output)
        self.assertTrue(urls[3].endswith('/private%2Fhistory/executions/private%2Frun/steps'))

    def test_count_and_minutes_are_independent_limits(self):
        for durations in (({'seconds': '720', 'nanos': 1},),
                          ({'seconds': '361'}, {'seconds': '301'}),
                          ({'nanos': 1},) * 3):
            runs = [dict(self.execution, executionId=str(i)) for i in range(len(durations))]
            with self.subTest(durations=durations), self.assertRaisesRegex(RuntimeError, 'exhausted'):
                self.check_history((None, self.histories), (None, {'executions': runs}),
                                   *((None, {'steps': [dict(self.step, deviceUsageDuration=d)]})
                                     for d in durations))

    def test_incomplete_malformed_or_duplicate_history_stops(self):
        for page in (None, {}, [], {'histories': []}, {'histories': [None]},
                     {'histories': [{'historyId': '..'}]}):
            with self.subTest(page=page), self.assertRaises(RuntimeError):
                self.check_history((None, page))
        for change in ({'executionId': ''}, {'state': 'inProgress'}, {'completionTime': None},
                       {'completionTime': {'nanos': 1}},
                       {'completionTime': {'seconds': '1000000', 'nanos': 1}}):
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                self.check_history((None, self.histories), (None, {'executions': [dict(self.execution, **change)]}))
        past = dict(self.execution, completionTime={'seconds': '1'})
        for more in ({'executions': [past]}, {'executions': [dict(past, executionId='other')],
                                              'nextPageToken': 'again'}, {}, None):
            with self.subTest(more=more), self.assertRaises(RuntimeError):
                self.check_history((None, self.histories),
                                   (None, {'executions': [past], 'nextPageToken': 'again'}),
                                   ('again', more))

    def test_step_detail_then_full_verified_matrix_cap(self):
        run = dict(self.execution, testExecutionMatrixId='private-matrix')
        missing = dict(self.step, runDuration={'seconds': '1'})
        del missing['deviceUsageDuration']
        prefix = [(None, self.histories), (None, {'executions': [run]}), (None, {'steps': [missing]})]
        urls, out = self.check_history(*prefix, (None, self.step))
        self.assertTrue(urls[-1].endswith('/steps/private-step'))
        self.assertIn('6 rounded device minutes', out)
        for bad in (None, dict(self.step, stepId='other'), dict(self.step, multiStep={})):
            with self.subTest(step=bad), self.assertRaises(RuntimeError):
                self.check_history(*prefix, (None, bad))

        link = {'projectId': 'private-project', 'historyId': 'private/history',
                'executionId': run['executionId'], 'stepId': self.step['stepId']}
        test = {'state': 'FINISHED', 'toolResultsStep': link}
        matrix = {'projectId': 'private-project', 'testMatrixId': 'private-matrix',
                  'state': 'FINISHED', 'outcomeSummary': 'SUCCESS', 'testExecutions': [test],
                  'testSpecification': {'testTimeout': '361s'}}
        prefix.append((None, missing))
        urls, out = self.check_history(*prefix, (None, matrix))
        self.assertTrue(urls[-1].endswith('/testMatrices/private-matrix'))
        self.assertIn('7 rounded device minutes', out)
        self.assertIn('full verified matrix timeout', out)
        singleton = dict(matrix, testExecutions=[dict(test, shard={'numShards': 1})])
        self.check_history(*prefix, (None, singleton))
        for change in ({'state': 'PENDING'}, {'outcomeSummary': 'FAILURE'}, {'flakyTestAttempts': 1},
                       {'testExecutions': [test, test]}, {'testExecutions': [dict(test, shard={})]},
                       {'testExecutions': [dict(test, shard={'numShards': 2})]},
                       {'testExecutions': [dict(test, shard={'numShards': 1, 'shardIndex': 1})]},
                       {'testExecutions': [dict(test, toolResultsStep=dict(link, historyId='other'))]},
                       {'testMatrixId': 'other'}, {'projectId': 'other'}, {'testSpecification': {}},
                       {'testSpecification': {'testTimeout': '1.0s'}},
                       {'testSpecification': {'testTimeout': '721s'}}):
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                self.check_history(*prefix, (None, dict(matrix, **change)))

    def test_steps_require_billed_usage_and_exactly_one_completed_test(self):
        prefix = [(None, self.histories), (None, {'executions': [self.execution]})]
        for change in ({'state': 'unknown'}, {'completionTime': {'seconds': '1000000'}},
                       {'multiStep': {}}, {'testExecutionStep': None}, {'toolExecutionStep': {}},
                       {'stepId': None}, {'deviceUsageDuration': None, 'runDuration': {'seconds': '1'}},
                       *({'deviceUsageDuration': d} for d in (
                           {}, '60s', {'seconds': 1}, {'seconds': '-1'}, {'nanos': True},
                           {'nanos': -1}, {'nanos': 10**9}))):
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                self.check_history(*prefix, (None, {'steps': [dict(self.step, **change)]}))
        for page in ({}, None, {'steps': []}, {'steps': [self.step], 'nextPageToken': 42}):
            with self.subTest(page=page), self.assertRaises(RuntimeError):
                self.check_history(*prefix, (None, page))
        with self.assertRaises(RuntimeError):
            self.check_history(*prefix, (None, {'steps': [self.step], 'nextPageToken': 's2'}),
                               ('s2', {'steps': [dict(self.step, stepId='next')]}))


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
