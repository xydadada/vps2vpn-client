"""Read-only project-wide Test Lab activity. Never emit account or history IDs."""
import os
import sys
import time
from urllib.parse import quote


def items(session, url, key, **params):
    while True:
        response = session.get(url, params=params, timeout=30)
        if not response.ok:
            raise RuntimeError(f'{key} unavailable (HTTP {response.status_code})')
        data = response.json()
        yield from data.get(key, [])
        if not data.get('nextPageToken'):
            return
        params['pageToken'] = data['nextPageToken']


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
