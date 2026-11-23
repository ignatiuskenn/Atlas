/* eslint-disable require-jsdoc, max-len */
import {randomUUID} from "node:crypto";
import {getFirestore, Timestamp} from "firebase-admin/firestore";
import {HttpsError} from "firebase-functions/v2/https";
export async function assertMaintenanceAvailable(): Promise<void> {
  const state = await getFirestore().doc("atlas_maintenance_control/state").get();
  if (state.get("active") === true && state.get("scope") !== "logs") throw new HttpsError("unavailable", "App is under maintenance. Please try again later.");
}

// Share the trash lease with server-side administrator mutations so permanent
// deletion cannot start halfway through an already-running account operation.
export async function withMaintenanceWrite<T>(uid: string | undefined, apply: () => Promise<T>): Promise<T> {
  if (!uid) throw new HttpsError("unauthenticated", "Sign in before changing ATLAS data.");
  const db = getFirestore();
  const lock = db.doc("atlas_trash_control/operation");
  const nonce = randomUUID();
  await db.runTransaction(async (tx) => {
    const [state, prior] = await tx.getAll(db.doc("atlas_maintenance_control/state"), lock);
    if (state.get("active") === true) throw new HttpsError("unavailable", "App is under maintenance. Please try again later.");
    if (prior.get("leaseUntil") instanceof Timestamp && prior.get("leaseUntil").toMillis() > Date.now()) throw new HttpsError("aborted", "Another administrator operation is running. Retry after it finishes.");
    tx.set(lock, {nonce, actorUid: uid, leaseUntil: Timestamp.fromMillis(Date.now() + 600000)});
  });
  try {
    return await apply();
  } finally {
    await db.runTransaction(async (tx) => {
      const current = await tx.get(lock);
      if (current.get("nonce") === nonce) tx.delete(lock);
    });
  }
}
