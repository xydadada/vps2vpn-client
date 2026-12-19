"""Check the ordered evidence emitted by the emulator-only ConnectTest."""
from pathlib import Path
import sys


def verify(text):
    suffix = ' request and marked 204 confirmed'
    expected = [
        'round 1 sample 1:', 'background', 'resumed',
        *(f'round 1 sample {n}:' for n in range(2, 7)),
        'round 2 sample 1:', 'round 3 sample 1:',
        'Wi-Fi before handover', 'emulated mobile data', 'Wi-Fi after handover',
        'reconnected after revocation',
    ]
    received = 0
    complete = passed = False
    for line in text.splitlines():
        if line == 'OK (1 test)':
            if not complete or passed:
                raise ValueError('unexpected JUnit success before or after the handover result')
            passed = True
        if suffix in line:
            if received >= len(expected) or line != 'PASS  ' + expected[received] + suffix:
                raise ValueError(f'unexpected handover receipt at sample {received + 1}')
            received += 1
        elif line == 'PASS  handover, revocation and recovery completed':
            if complete:
                raise ValueError('duplicate handover completion')
            if received != len(expected):
                raise ValueError(f'missing handover receipt for {expected[received]}')
            complete = True
    if not passed:
        raise ValueError('missing handover completion or JUnit success')


if __name__ == '__main__':
    try:
        verify(Path(sys.argv[1]).read_text(encoding='utf-8'))
    except ValueError as error:
        sys.exit(str(error))
