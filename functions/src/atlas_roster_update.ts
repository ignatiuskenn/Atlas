/* eslint-disable require-jsdoc, valid-jsdoc, max-len */
import "./global_options";
import {getAuth} from "firebase-admin/auth";
import {getFirestore, Timestamp} from "firebase-admin/firestore";
import {HttpsError, onCall} from "firebase-functions/v2/https";

/** Only Auth is mutated here. File parsing and all data writes run on-device. */
export async function deleteRosterAuth(actorUid: string, input: {jobPath?: unknown; recordId?: unknown; nonce?: unknown}): Promise<{success: boolean}> {
  const db = getFirestore();
  const jobPath = String(input.jobPath ?? "");
  const recordId = String(input.recordId ?? "");
  if (!/^admins\/[A-Za-z0-9_-]+\/rosterJobs\/[A-Za-z0-9_-]+$/.test(jobPath) || !/^[A-Za-z0-9_-]{1,128}$/.test(recordId)) throw new HttpsError("invalid-argument", "Choose a valid student update.");
  const [actor, admin, control, lock, job, target, student] = await db.getAll(
    db.doc(`users/${actorUid}`), db.doc(`admins/${actorUid}`),
    db.doc("atlas_maintenance_control/state"), db.doc("atlas_trash_control/operation"),
    db.doc(jobPath), db.doc(`atlas_roster_targets/${recordId}`), db.doc(`students/${recordId}`));
  if (actor.get("role") !== "superAdmin" || actor.get("isActive") !== true || admin.get("role") !== "superAdmin" || admin.get("isActive") !== true) throw new HttpsError("permission-denied", "Only a super admin can continue.");
  if (control.get("active") !== true || control.get("operation") !== "rosterUpdate" || control.get("mode") !== "directAuthOnly" || control.get("jobPath") !== jobPath || control.get("nonce") !== input.nonce || control.get("startedBy") !== actorUid || lock.get("nonce") !== input.nonce || lock.get("actorUid") !== actorUid || !(lock.get("leaseUntil") instanceof Timestamp) || lock.get("leaseUntil").toMillis() <= Date.now() || job.get("mode") !== "directAuthOnly" || job.get("status") !== "running" || target.get("jobPath") !== jobPath || target.get("recordId") !== recordId) throw new HttpsError("failed-precondition", "Resume this update from Maintenance.");
  const uid = target.get("uid");
  if (!uid) return {success: true};
  if (typeof uid !== "string" || uid === actorUid || student.get("uid") !== uid || student.get("studentId") !== target.get("studentId") || student.get("accountStatus") !== "deleting") throw new HttpsError("failed-precondition", "The student account changed. Review it first.");
  const [user, protectedAdmin] = await db.getAll(db.doc(`users/${uid}`), db.doc(`admins/${uid}`));
  if (protectedAdmin.exists || user.get("role") !== "student" || (user.get("studentRecordId") && user.get("studentRecordId") !== recordId) || (user.get("accountId") && user.get("accountId") !== target.get("studentId"))) throw new HttpsError("permission-denied", "This account cannot be deleted here.");
  try {
    await getAuth().deleteUser(uid);
  } catch (error) {
    if ((error as {code?: string}).code !== "auth/user-not-found") throw error;
  }
  return {success: true};
}
export const deleteStudentRosterAuth = onCall({region: "asia-southeast1", timeoutSeconds: 60, memory: "256MiB", cpu: "gcf_gen1", maxInstances: 1, concurrency: 1}, async (request) => {
  if (!request.auth) throw new HttpsError("unauthenticated", "Sign in again.");
  return deleteRosterAuth(request.auth.uid, request.data ?? {});
});
