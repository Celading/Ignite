package ignite.middleware

import std.collection.{ArrayList, HashMap}
import std.sync.Mutex
import std.time.MonoTime

public enum IdempotencyClaim {
    | IdempotencyStarted(String)
    | IdempotencyReplayed(IdempotencyValue)
    | IdempotencyConflict
    | IdempotencyInFlight
    | IdempotencyCapacityExceeded
}

/// All three operations must share an atomic store boundary across consumers.
public interface AtomicIdempotencyStore <: IdempotencyStore {
    func tryBegin(key: String, fingerprint: String, now: MonoTime, lifetime: Duration): IdempotencyClaim
    func complete(key: String, reservation: String, response: MiddlewareResponseSnapshot, now: MonoTime): Unit
    func abandon(key: String, reservation: String): Unit
}

class MemoryIdempotencyEntry {
    let fingerprint: String
    let reservation: String
    var completedAt: MonoTime
    var value: ?IdempotencyValue

    init(fingerprint: String, reservation: String, now: MonoTime, value: ?IdempotencyValue) {
        this.fingerprint = fingerprint
        this.reservation = reservation
        completedAt = now
        this.value = value
    }
}

public class MemoryIdempotencyStore <: AtomicIdempotencyStore {
    let entries = HashMap<String, MemoryIdempotencyEntry>()
    let mtx = Mutex()
    let maxEntries: Int64
    var nextReservation: UInt64 = 0

    public init(maxEntries!: Int64 = 4096) {
        if (maxEntries <= 0) { throw Exception("idempotency maxEntries must be positive") }
        this.maxEntries = maxEntries
    }

    public override func tryBegin(key: String, fingerprint: String, now: MonoTime,
                                  lifetime: Duration): IdempotencyClaim {
        synchronized(mtx) {
            if (let Some(entry) <- entries.get(key)) {
                if (entry.value.isNone() || now - entry.completedAt < lifetime) {
                    if (entry.fingerprint != fingerprint) { return IdempotencyConflict }
                    if (let Some(value) <- entry.value) { return IdempotencyReplayed(value) }
                    return IdempotencyInFlight
                }
                entries.remove(key)
            }
            if (entries.size >= maxEntries) {
                removeExpired(now, lifetime)
                if (entries.size >= maxEntries) { return IdempotencyCapacityExceeded }
            }
            nextReservation += 1
            let reservation = nextReservation.toString()
            entries.add(key, MemoryIdempotencyEntry(fingerprint, reservation, now, None))
            IdempotencyStarted(reservation)
        }
    }

    public override func complete(key: String, reservation: String,
                                  response: MiddlewareResponseSnapshot, now: MonoTime): Unit {
        synchronized(mtx) {
            if (let Some(entry) <- entries.get(key)) {
                if (entry.reservation == reservation && entry.value.isNone()) {
                    entry.value = Some(IdempotencyValue(response.body, response: Some(response)))
                    entry.completedAt = now
                }
            }
        }
    }

    public override func abandon(key: String, reservation: String): Unit {
        synchronized(mtx) {
            if (let Some(entry) <- entries.get(key)) {
                if (entry.reservation == reservation && entry.value.isNone()) { entries.remove(key) }
            }
        }
    }

    public override func getFresh(key: String, now: MonoTime, lifetime: Duration): ?IdempotencyValue {
        synchronized(mtx) {
            if (let Some(entry) <- entries.get(key)) {
                if (entry.value.isSome() && now - entry.completedAt >= lifetime) {
                    entries.remove(key)
                    return None
                }
                return entry.value
            }
            None
        }
    }

    // Retained for direct store consumers. Middleware uses atomic complete().
    public override func put(key: String, body: String, now: MonoTime): Unit {
        synchronized(mtx) {
            if (let Some(entry) <- entries.get(key)) {
                if (entry.value.isNone()) { throw Exception("cannot overwrite in-flight idempotency work") }
            } else if (entries.size >= maxEntries) {
                throw Exception("idempotency store capacity exceeded")
            }
            entries.add(key, MemoryIdempotencyEntry("", "", now, Some(IdempotencyValue(body))))
        }
    }

    public override func cleanupExpired(now: MonoTime, lifetime: Duration): Unit {
        synchronized(mtx) { removeExpired(now, lifetime) }
    }

    func removeExpired(now: MonoTime, lifetime: Duration): Unit {
        let stale = ArrayList<String>()
        for ((key, entry) in entries) {
            // Never expire a reservation while its handler may still be running.
            if (entry.value.isSome() && now - entry.completedAt >= lifetime) { stale.add(key) }
        }
        for (key in stale) { entries.remove(key) }
    }
}
