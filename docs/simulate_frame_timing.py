"""Offline Omni voice JSON-plan timing model, in milliseconds. No device access."""
from bisect import bisect_right
from statistics import mean

def simulate(period=1000, min_gap=1050, timeout=750, extra=550):
    # Ready connection, no jitter or network delay, 60s sample plus lookahead.
    frames = list(range(0, 64000, period))
    sent = []
    for frame in frames:
        if not sent or frame - sent[-1] >= min_gap:
            sent.append(frame)
    waits, stale = [], []
    for end in range(0, 60000, 10):
        next_capture = frames[bisect_right(frames, end)]
        verify = min(next_capture, end + timeout) + extra
        waits.append(verify - end)
        stale.append(sent[bisect_right(sent, end)] > verify)
    return sum(t < 60000 for t in sent), mean(waits), mean(stale)

if __name__ == '__main__':
    for period in (1000, 1050, 500, 250):
        count, delay, stale = simulate(period)
        print(f'capture={period}ms  sent/min={count}  wait={delay:.1f}ms  no_new_send={stale:.1%}')
