/* eslint-disable require-jsdoc, valid-jsdoc */
import {createHash} from "node:crypto";
import {
  DocumentReference, FieldValue, getFirestore, Transaction,
} from "firebase-admin/firestore";

export const counterFields = [
  "present", "absent", "excused", "inOnly", "outOnly",
  "totalServicePoints", "attendanceCount",
] as const;
export const shardCount = 64;

export function shardId(eventId: string, studentId: string): string {
  const eventHash = createHash("sha256").update(eventId).digest("hex");
  const studentHash = createHash("sha256")
    .update(studentId.trim().toUpperCase()).digest();
  return `${eventHash}_${studentHash.readUInt32BE(0) % shardCount}`;
}

export function sumCounters(
  base: Record<string, unknown>,
  shards: Record<string, unknown>[]
): Record<string, number> {
  const totals: Record<string, number> = {};
  for (const field of counterFields) {
    let total = Number(base[field] ?? 0);
    if (!Number.isFinite(total)) total = 0;
    for (const shard of shards) {
      const delta = Number(shard[field] ?? 0);
      if (Number.isFinite(delta)) total += delta;
    }
    // Negative shard deltas are intentional; clamp only the final total.
    totals[field] = Math.max(0, total);
  }
  return totals;
}

/** Capture existing totals once; subsequent calls perform only one read. */
export async function ensureEventCounters(eventId: string): Promise<void> {
  const db = getFirestore();
  const ref = db.collection("events").doc(eventId);
  const snapshot = await ref.get();
  if (!snapshot.exists || snapshot.get("attendanceCounterVersion") === 1) {
    return;
  }
  await db.runTransaction(async (tx) => {
    const current = await tx.get(ref);
    if (!current.exists || current.get("attendanceCounterVersion") === 1) {
      return;
    }
    const base = sumCounters(current.data() ?? {}, []);
    if (current.get("attendanceCount") == null) {
      base.attendanceCount = counterFields.slice(0, 5)
        .reduce((total, field) => total + base[field], 0);
    }
    tx.update(ref, {
      attendanceCounterVersion: 1, attendanceCounterBase: base,
    });
  });
}

/** Atomic deltas share the attendance/student transaction and need no read. */
export function writeCounterDelta(
  tx: Transaction,
  eventId: string,
  studentId: string,
  deltas: Record<string, number>
): void {
  if (Object.values(deltas).every((delta) => delta === 0)) return;
  const updates: Record<string, unknown> = {eventId, pending: true};
  for (const [field, delta] of Object.entries(deltas)) {
    if (!counterFields.includes(field as typeof counterFields[number])) {
      throw new Error(`Unknown counter: ${field}`);
    }
    if (delta !== 0) updates[field] = FieldValue.increment(delta);
  }
  tx.set(getFirestore().collection("attendanceCounterShards")
    .doc(shardId(eventId, studentId)), updates, {merge: true});
}

/** Acknowledge shards atomically so concurrent deltas survive. */
export async function flushEventCounters(eventId: string): Promise<void> {
  const db = getFirestore();
  const ref = db.collection("events").doc(eventId);
  await db.runTransaction(async (tx) => {
    const event = await tx.get(ref);
    const shards = await tx.get(db.collection("attendanceCounterShards")
      .where("eventId", "==", eventId));
    if (!event.exists || event.get("status") === "deleting") {
      for (const shard of shards.docs) tx.delete(shard.ref);
      return;
    }
    if (event.get("attendanceCounterVersion") !== 1) return;
    const totals = sumCounters(event.get("attendanceCounterBase") ?? {},
      shards.docs.map((shard) => shard.data()));
    const changed = counterFields.some((field) =>
      Number(event.get(field) ?? 0) !== totals[field]);
    if (changed) {
      tx.update(ref, {...totals,
        attendanceSummaryUpdatedAt: FieldValue.serverTimestamp()});
    }
    for (const shard of shards.docs) {
      if (shard.get("pending") === true) {
        tx.update(shard.ref, {pending: false});
      }
    }
  });
}

/** Maintenance only: reset baseline and deltas atomically after a rebuild. */
export async function replaceCounterBaseline(
  ref: DocumentReference,
  totals: Record<string, number>
): Promise<void> {
  const db = getFirestore();
  await db.runTransaction(async (tx) => {
    await tx.get(ref);
    const shards = await tx.get(db.collection("attendanceCounterShards")
      .where("eventId", "==", ref.id));
    for (const shard of shards.docs) tx.delete(shard.ref);
    tx.update(ref, {...totals, attendanceCounterVersion: 1,
      attendanceCounterBase: sumCounters(totals, []),
      countersRebuiltAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp()});
  });
}

/** Empty ticks read one query, rather than polling all historical events. */
export async function aggregateDirtyAttendanceCounters(): Promise<void> {
  const dirty = await getFirestore().collection("attendanceCounterShards")
    .where("pending", "==", true).get();
  const eventIds = new Set(dirty.docs.map((doc) => String(doc.get("eventId"))));
  for (const eventId of eventIds) await flushEventCounters(eventId);
}
