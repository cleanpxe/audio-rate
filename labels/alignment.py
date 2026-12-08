"""Match buffered RR packets to ordered ECG intervals on an aligned clock."""

from bisect import bisect_left, bisect_right
from dataclasses import dataclass


@dataclass(frozen=True)
class AlignedBeat:
    host_ns: int
    rr_ms: float


def match_packets(packets, peaks_ns, *, max_delay_ns, tolerance_ms):
    """Return matched beats and disputed interval count.

    Packet intervals are ordered oldest first. Match complete, contiguous
    sequences without reusing ECG intervals. Ambiguous best matches are
    disputed. The caller supplies ECG peaks already mapped to the host clock.
    """
    if any(b <= a for a, b in zip(peaks_ns, peaks_ns[1:])):
        raise ValueError("ECG peaks must be strictly increasing")
    matched = []
    disputed = 0
    previous_endpoint = 0
    previous_arrival = None
    for arrival, intervals in packets:
        if previous_arrival is not None and arrival <= previous_arrival:
            raise ValueError("RR packets must have strictly increasing arrival times")
        previous_arrival = arrival
        if not intervals:
            continue
        first = max(previous_endpoint + 1,
                    bisect_left(peaks_ns, arrival - max_delay_ns))
        stop = bisect_right(peaks_ns, arrival)
        candidates = []
        for start in range(first, stop - len(intervals) + 1):
            residuals = [
                abs((peaks_ns[i] - peaks_ns[i - 1]) / 1e6 - rr)
                for i, rr in enumerate(intervals, start)
            ]
            if max(residuals) <= tolerance_ms:
                candidates.append((sum(residuals), start))
        candidates.sort()
        if not candidates or (
            len(candidates) > 1 and candidates[1][0] - candidates[0][0] < 0.001
        ):
            disputed += len(intervals)
            continue
        _, start = candidates[0]
        matched.extend(AlignedBeat(peaks_ns[i], rr)
                       for i, rr in enumerate(intervals, start))
        previous_endpoint = start + len(intervals) - 1
    return matched, disputed
