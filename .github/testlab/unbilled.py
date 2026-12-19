"""Fail closed before a free-only Test Lab run. Never log account details."""
import json
import os
import subprocess
import sys


def unbilled(info, project):
    return (isinstance(info, dict) and bool(project)
            and info.get('projectId') == project
            and info.get('billingEnabled') is False
            and not info.get('billingAccountName'))


def main():
    project = os.environ['PROJECT']
    result = subprocess.run(
        ['gcloud', 'billing', 'projects', 'describe', project, '--format=json', '--quiet'],
        capture_output=True, text=True, timeout=60)
    if result.returncode:
        kind = next((tag for tag in ('SERVICE_DISABLED', 'PERMISSION_DENIED', 'NOT_FOUND')
                     if tag in result.stderr), 'unavailable')
        sys.exit(f'Could not verify billing ({kind}). No phone requested.')
    if not unbilled(json.loads(result.stdout), project):
        sys.exit('Billing is enabled, linked or inconclusive. No phone requested.')
    print('Project confirmed unbilled.')


if __name__ == '__main__':
    main()
