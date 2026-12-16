"""Read-only project-wide Test Lab activity. Never emit account or history IDs."""
import os
import re
import sys
import time
from urllib.parse import quote


class HistoryError(RuntimeError):
    """A project-independent reason why history cannot authorize a phone."""


def items(session, url, key, *, strict=False, **params):
    seen = set()
    while True:
        response = session.get(url, params=params, timeout=30)
        if not response.ok:
            raise HistoryError(f'{key} unavailable (HTTP {response.status_code})')
        data = response.json()
        if not isinstance(data, dict):
            raise HistoryError(f'Invalid {key} page')
        page = data.get(key, [])
        if not isinstance(page, list) or (strict and not page):
            raise HistoryError(f'Empty or invalid {key} page')
        yield from page
        token = data.get('nextPageToken', '')
        if token == '':
            return
        if not isinstance(token, str) or not token.strip() or token in seen:
            raise HistoryError(f'Invalid {key} continuation')
        seen.add(token)
        params['pageToken'] = token


def records(session, url, key, id_key):
    seen = set()
    for row in items(session, url, key, strict=True, pageSize=100):
        identifier = row.get(id_key) if isinstance(row, dict) else None
        if (not isinstance(identifier, str) or not identifier.strip()
                or identifier in ('.', '..') or identifier in seen):
            raise HistoryError(f'Missing or duplicate {key} identifier')
        seen.add(identifier)
        yield quote(identifier, safe=''), row


def nanoseconds(value):
    if not isinstance(value, dict):
        raise HistoryError('Missing timestamp or device usage')
    seconds = value.get('seconds', '0')
    nanos = value.get('nanos', 0)
    if (not isinstance(seconds, str) or not re.fullmatch(r'[0-9]{1,12}', seconds)
            or type(nanos) is not int or not 0 <= nanos < 10**9):
        raise HistoryError('Invalid timestamp or device usage')
    total = int(seconds) * 10**9 + nanos
    if not total:
        raise HistoryError('Unknown timestamp or device usage')
    return total


def completed(row, now_ns):
    if str(row.get('state')).lower() != 'complete':
        raise HistoryError('Unfinished activity')
    end = nanoseconds(row.get('completionTime'))
    if end < 10**9:
        raise HistoryError('Missing completion seconds')
    if end > now_ns:
        raise HistoryError('Future completion time')
    return end


def detail(session, url, kind, fields):
    response = session.get(url, params={'fields': fields}, timeout=30)
    if not response.ok:
        raise HistoryError(f'{kind} detail unavailable (HTTP {response.status_code})')
    row = response.json()
    if not isinstance(row, dict):
        raise HistoryError(f'Invalid {kind} detail')
    return row


def matrix_bound(session, project, hid, run, step):
    # https://firebase.google.com/docs/test-lab/reference/testing/rest/v1/projects.testMatrices
    # testTimeout is the enforced maximum execution time. Charge the full cap
    # only for one successfully completed, unsharded, cross-linked test.
    mid = run.get('testExecutionMatrixId')
    if not isinstance(mid, str) or not re.fullmatch(r'[a-zA-Z0-9_-]+', mid):
        raise HistoryError('No device usage or linked matrix ID')
    matrix = detail(
        session, f'https://testing.googleapis.com/v1/projects/{project}/testMatrices/{mid}',
        'matrix', 'projectId,testMatrixId,state,outcomeSummary,flakyTestAttempts,'
        'testSpecification(testTimeout),testExecutions(state,toolResultsStep,shard)')
    tests = matrix.get('testExecutions')
    flaky = matrix.get('flakyTestAttempts', 0)
    if (matrix.get('projectId') != project or matrix.get('testMatrixId') != mid
            or matrix.get('state') != 'FINISHED' or matrix.get('outcomeSummary') != 'SUCCESS'
            or type(flaky) is not int or flaky != 0 or not isinstance(tests, list) or len(tests) != 1):
        raise HistoryError('Expected one successful matrix without flaky retries')
    test = tests[0]
    expected = {'projectId': project, 'historyId': hid, 'executionId': run['executionId'],
                'stepId': step['stepId']}
    if not isinstance(test, dict) or test.get('state') != 'FINISHED':
        raise HistoryError('Matrix execution did not finish')
    if 'shard' in test:
        shard = test['shard']
        if (not isinstance(shard, dict) or type(shard.get('numShards')) is not int
                or shard['numShards'] != 1 or type(shard.get('shardIndex', 0)) is not int
                or shard.get('shardIndex', 0) != 0):
            raise HistoryError('Matrix does not establish a single shard')
    link = test.get('toolResultsStep')
    if not isinstance(link, dict):
        raise HistoryError('Matrix step link unavailable')
    for key, value in expected.items():
        if link.get(key) != value:
            raise HistoryError(f'Matrix step link mismatch on {key}')
    spec = matrix.get('testSpecification')
    limit = spec.get('testTimeout') if isinstance(spec, dict) else None
    if not isinstance(limit, str) or not re.fullmatch(r'[1-9][0-9]{0,3}s', limit):
        raise HistoryError('No explicit whole-second matrix timeout')
    return int(limit[:-1]) * 10**9


def check_step(step, end):
    if ('multiStep' in step or 'toolExecutionStep' in step
            or not isinstance(step.get('testExecutionStep'), dict)):
        raise HistoryError('Expected one unrepeated test step per execution')
    return completed(step, end)


def require_free(session, project, now_ns):
    # Count every recent execution as physical, irrespective of device labels.
    # https://firebase.google.com/docs/test-lab/usage-quotas-pricing
    # Round actual usage or a verified upper bound up separately for each device.
    root = f'https://toolresults.googleapis.com/toolresults/v1beta3/projects/{project}/histories'
    cutoff = now_ns - 48 * 3600 * 10**9
    minute = 60 * 10**9
    recent = minutes = 0
    for hid, history in records(session, root, 'histories', 'historyId'):
        executions = f'{root}/{hid}/executions'
        for eid, run in records(session, executions, 'executions', 'executionId'):
            end = completed(run, now_ns)
            if end < cutoff:
                continue
            recent += 1
            url = f'{executions}/{eid}/steps'
            steps = list(records(session, url, 'steps', 'stepId'))
            if len(steps) != 1:
                raise HistoryError('Expected one test step per execution')
            sid, step = steps[0]
            step_end = check_step(step, end)
            if 'deviceUsageDuration' not in step:
                full = detail(session, f'{url}/{sid}', 'step',
                              'stepId,state,completionTime,deviceUsageDuration,multiStep,testExecutionStep')
                if full.get('stepId') != step['stepId'] or check_step(full, end) != step_end:
                    raise HistoryError('Step detail does not match the listing')
                step = full
            if 'deviceUsageDuration' in step:
                duration = nanoseconds(step['deviceUsageDuration'])
            else:
                duration = matrix_bound(session, project, history['historyId'], run, step)
                print('Device usage omitted. Counting the full verified matrix timeout.')
            minutes += (duration + minute - 1) // minute
    print(f'48h history: {recent} single-device tests, {minutes} rounded device minutes.')
    # Leave headroom under both five runs and 30 minutes for one six-minute test.
    # Tool Results is a snapshot, not a reservation against other project users.
    if recent > 2 or minutes > 12:
        raise HistoryError('Conservative preview allowance exhausted')
    print('History fits the limit for one six-minute physical preview.')


def activity(session, project, now):
    root = f'https://toolresults.googleapis.com/toolresults/v1beta3/projects/{project}/histories'
    count = recent = unfinished = 0
    for history in items(session, root, 'histories', pageSize=100):
        hid = quote(history['historyId'], safe='')
        for run in items(session, f'{root}/{hid}/executions', 'executions', pageSize=100):
            count += 1
            if run.get('state', '').lower() != 'complete':
                unfinished += 1
            elif int(run['completionTime']['seconds']) >= now - 48 * 60 * 60:
                recent += 1
    print(f'Project history: {count} executions, {recent} completed within 48h, {unfinished} not complete.')
    return count, recent, unfinished


def quotas(session, project):
    url = ('https://serviceusage.googleapis.com/v1beta1/projects/'
           f'{project}/services/testing.googleapis.com/consumerQuotaMetrics')
    for metric in items(session, url, 'metrics', view='FULL'):
        if any(k in metric['metric'].lower() for k in ('device', 'physical', 'test_execution')):
            for limit in metric.get('consumerQuotaLimits', []):
                values = [b.get('effectiveLimit') for b in limit.get('quotaBuckets', [])]
                print('Test Lab quota:', metric['metric'], limit.get('unit'), values)


def require_unused(count, recent, unfinished):
    # One device, 6 min, no flaky reruns. The first run fits both daily grants:
    # https://firebase.google.com/docs/test-lab/usage-quotas-pricing
    # Refuse even an empty project so a missing history cannot look like unused quota.
    if count <= 0 or recent or unfinished:
        sys.exit('Could not confirm an idle project. No phone requested.')
    print('No Test Lab execution in progress or completed in the last 48 hours.')


def main():
    import google.auth
    from google.auth.transport.requests import AuthorizedSession
    credentials, _ = google.auth.default(scopes=['https://www.googleapis.com/auth/cloud-platform'])
    project = quote(os.environ['PROJECT'], safe='')
    with AuthorizedSession(credentials) as session:
        if sys.argv[1:] == ['--require-free']:
            try:
                require_free(session, project, time.time_ns())
            except HistoryError as error:
                sys.exit(f'{error}. No phone requested.')
            except Exception:
                # Transport errors may include URLs with private identifiers.
                sys.exit('Could not verify Test Lab history. No phone requested.')
            return
        try:
            quotas(session, project)
        except RuntimeError as error:
            print(error)
        counts = activity(session, project, time.time())
        if sys.argv[1:] == ['--require-unused']:
            require_unused(*counts)
        elif sys.argv[1:]:
            sys.exit('Unknown activity check.')


if __name__ == '__main__':
    main()
