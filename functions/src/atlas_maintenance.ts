/* eslint-disable require-jsdoc, valid-jsdoc, max-len */
import "./global_options";
import {randomUUID} from "node:crypto";
import {getFirestore, FieldValue, Timestamp, DocumentReference} from "firebase-admin/firestore";
import {getAuth} from "firebase-admin/auth";
import {getStorage} from "firebase-admin/storage";
import {HttpsError, onCall} from "firebase-functions/v2/https";
import {authorize, runTrashOperation, archiveAttendance, Context} from "./atlas_trash";

type Scope = "students" | "events" | "logs" | "all";
type Data = Record<string, any>; // eslint-disable-line @typescript-eslint/no-explicit-any
const db = () => getFirestore();
const stateRef = () => db().doc("atlas_maintenance_control/state");
const publicStateRef = () => db().doc("atlas_maintenance_status/state");
const lockRef = () => db().doc("atlas_trash_control/operation");
const now = () => FieldValue.serverTimestamp();
const roles = ["admin", "superAdmin"];
function validId(value: unknown): string {
  if (typeof value !== "string" || !/^[A-Za-z0-9_-]{10,100}$/.test(value)) throw new HttpsError("invalid-argument", "A valid maintenance request is required.");
  return value;
}
async function deleteTree(ref: DocumentReference): Promise<void> {
  // Explicit page limits keep individual Firestore commits small.
  for (const child of await ref.listCollections()) {
    for (;;) {
      const rows = await child.limit(100).get();
      if (rows.empty) break;
      for (const row of rows.docs) await deleteTree(row.ref);
    }
  }
  await ref.delete();
}
async function protectedAdmins(): Promise<Set<string>> {
  const [admins, users, trash] = await Promise.all([db().collection("admins").get(), db().collection("users").where("role", "in", roles).get(), db().collection("trashed_admins").get()]);
  const trashed = new Set(trash.docs.map((d) => d.id));
  // Preserve any live admin identity, even a temporarily inconsistent profile.
  return new Set([...admins.docs, ...users.docs].filter((d) => d.get("role") === "superAdmin" || !trashed.has(d.id)).map((d) => d.id));
}
async function cleanupEntityFiles(job: DocumentReference, scope: Scope, deadline: number): Promise<boolean> {
  if (scope === "logs") return true;
  const snapshot = await job.get();
  const token = snapshot.get("storageToken") as string | undefined;
  const [files, next] = await getStorage().bucket().getFiles({maxResults: 100, autoPaginate: false, ...(token ? {pageToken: token} : {})});
  const protectedUids = await protectedAdmins();
  const matches = files.filter((f) => scope === "all" || (scope === "students" ? /^(excuse_letters|student_uploads|students)\//.test(f.name) || !!f.metadata.metadata?.uid : /^(excuse_letters|events)\//.test(f.name) || !!f.metadata.metadata?.eventId)).filter((f) => scope !== "students" || !protectedUids.has(String(f.metadata.metadata?.uid ?? "")));
  await Promise.all(matches.map((f) => f.delete({ignoreNotFound: true})));
  const nextToken = next?.pageToken;
  await job.update({storageToken: nextToken ?? FieldValue.delete(), filesDeleted: FieldValue.increment(matches.length), updatedAt: now()});
  if (!nextToken) return true;
  if (Date.now() >= deadline) return false;
  return false; // One storage page per checkpoint, caller continues within budget.
}
export async function runMaintenance(scope: Scope, jobId: string, uid: string, ownerUid = uid, budgetMs = 65000): Promise<Data> {
  const actor = await authorize(uid, true);
  if (!["students", "events", "logs", "all"].includes(scope)) throw new HttpsError("invalid-argument", "Choose a supported maintenance action.");
  jobId = validId(jobId);
  if (!ownerUid || ownerUid.includes("/")) throw new HttpsError("invalid-argument", "Invalid maintenance owner.");
  const job = db().doc(`admins/${ownerUid}/maintenanceJobs/${jobId}`);
  if (ownerUid !== uid && !(await job.get()).exists) throw new HttpsError("not-found", "The maintenance operation was not found.");
  const nonce = randomUUID();
  if (!(await job.get()).exists && scope !== "all" && scope !== "logs") {
    for (const name of ["trashed_students", "trashed_events"]) {
      if (!(await db().collection(name).where("state", "==", "restoring").limit(1).get()).empty) throw new HttpsError("failed-precondition", "Finish the interrupted restoration in Trash before starting bulk deletion.");
    }
  }
  await db().runTransaction(async (tx) => {
    const [state, lock, saved] = await tx.getAll(stateRef(), lockRef(), job);
    if (saved.exists && saved.get("scope") !== scope) throw new HttpsError("failed-precondition", "This request belongs to another maintenance action.");
    if (saved.get("status") === "complete") return;
    if (state.get("active") === true && state.get("jobPath") !== job.path) throw new HttpsError("failed-precondition", "Resume the existing permanent deletion before starting another one.");
    if (lock.get("leaseUntil") instanceof Timestamp && lock.get("leaseUntil").toMillis() > Date.now()) throw new HttpsError("aborted", "Another operation is still running. Wait before retrying.");
    tx.set(lockRef(), {nonce, leaseUntil: Timestamp.fromMillis(Date.now() + 600000), actorUid: uid});
    tx.set(publicStateRef(), {active: true, scope, updatedAt: now()});
    tx.set(stateRef(), {active: true, jobPath: job.path, scope, startedBy: uid, startedAt: state.get("startedAt") ?? now()});
    if (!saved.exists) tx.create(job, {scope, status: "running", phase: scope === "all" ? "allData" : scope === "logs" ? "logs" : "entities", processed: 0, filesDeleted: 0, startedAt: now(), updatedAt: now()});
    else tx.update(job, {status: "running", lastError: FieldValue.delete(), updatedAt: now()});
  });
  if ((await job.get()).get("status") === "complete") return {success: true, complete: true};
  const deadline = Date.now() + Math.min(65000, Math.max(1, budgetMs));
  const checkpoint = async (data: Data) => job.update({...data, updatedAt: now()});
  try {
    const protectedUids = await protectedAdmins();
    while (Date.now() < deadline) {
      const saved = (await job.get()).data()!;
      if (saved.phase === "entities") {
        const kind = scope === "students" ? "student" : "event";
        let id: string = saved.currentId || "";
        if (!id) {
          const [live, trash] = await Promise.all([db().collection(scope === "students" ? "students" : "events").limit(1).get(), db().collection(scope === "students" ? "trashed_students" : "trashed_events").limit(1).get()]);
          id = trash.docs[0]?.id || live.docs[0]?.id || "";
          if (!id) {
            await checkpoint({phase: scope === "students" ? "orphanAttendance" : "cleanup"}); continue;
          }
          if (kind === "student" && protectedUids.has(id)) throw new HttpsError("failed-precondition", "A student identity conflicts with an administrator. Correct it before deletion.");
          await checkpoint({currentId: id});
        }
        const root = db().doc(`${kind === "student" ? "trashed_students" : "trashed_events"}/${id}`);
        const archived = await root.get();
        const liveRef = db().doc(`${kind === "student" ? "students" : "events"}/${id}`);
        if (!archived.exists && !(await liveRef.get()).exists) {
          // A preceding invocation finished purge but lost its checkpoint response.
          await checkpoint({currentId: FieldValue.delete(), processed: FieldValue.increment(1)});
          continue;
        }
        if (!archived.exists || archived.get("state") === "trashing") await runTrashOperation("trash", kind, id, uid, "", nonce);
        const latest = await root.get();
        if (latest.get("state") === "restoring") throw new HttpsError("failed-precondition", "An item has an interrupted restoration. Finish it before starting bulk deletion.");
        await runTrashOperation("purge", kind, id, uid, "", nonce);
        await checkpoint({currentId: FieldValue.delete(), processed: FieldValue.increment(1)});
      } else if (saved.phase === "orphanAttendance") {
        const rows = await db().collectionGroup("attendance").limit(80).get();
        const records = rows.docs.filter((row) => row.ref.parent.parent?.parent.id === "events");
        if (!records.length) {
          await checkpoint({phase: "cleanup"}); continue;
        }
        for (const row of records) {
          const ctx: Context = {nonce, kind: "student", id: String(row.get("studentRecordId") ?? row.get("uid") ?? row.get("studentUid") ?? "orphan"), actor, root: job};
          if (protectedUids.has(ctx.id)) throw new HttpsError("failed-precondition", "An attendance identity conflicts with an administrator.");
          await archiveAttendance(ctx, row.ref);
        }
      } else if (saved.phase === "cleanup") {
        const names = scope === "students" ? ["eligible_students", "student_ids", "student_private", "registration_faces", "face_change_requests", "excuseLetters", "offlineAttendanceRequests", "attendanceSubmissions", "attendanceCounterShards", "excuses", "trashed_attendance"] : ["attendanceClosures", "excuseLetters", "offlineAttendanceRequests", "attendanceSubmissions", "attendanceCounterShards", "excuses", "trashed_attendance"];
        const index = saved.cleanupIndex || 0;
        if (index < names.length) {
          const rows = await db().collection(names[index]).limit(100).get();
          if (rows.empty) await checkpoint({cleanupIndex: index + 1});
          else for (const row of rows.docs) await deleteTree(row.ref);
        } else if (scope === "students") await checkpoint({phase: "orphanUsers"});
        else await checkpoint({phase: "archives"});
      } else if (saved.phase === "orphanUsers") {
        const users = await db().collection("users").where("role", "==", "student").limit(80).get();
        if (users.empty) {
          await checkpoint({phase: "archives"}); continue;
        }
        for (const user of users.docs) {
          if (protectedUids.has(user.id)) throw new HttpsError("failed-precondition", "A student profile conflicts with an administrator.");
          try {
            await getAuth().deleteUser(user.id);
          } catch (error) {
            if ((error as {code?: string}).code !== "auth/user-not-found") throw error;
          }
          await deleteTree(user.ref);
        }
      } else if (saved.phase === "archives") {
        // Discard archived dependencies, including copies owned by still-trashed counterpart entities.
        let query = db().collection("trashed_documents").orderBy("__name__").limit(100);
        if (saved.archiveCursor) query = query.startAfter(saved.archiveCursor);
        const rows = await query.get();
        if (rows.empty) {
          await checkpoint({phase: "storage"}); continue;
        }
        for (const row of rows.docs) {
          if (scope === "events" ? !!row.get("eventId") : !!row.get("uid") && !protectedUids.has(row.get("uid"))) await deleteTree(row.ref);
        }
        await checkpoint({archiveCursor: rows.docs[rows.size - 1].id});
      } else if (saved.phase === "logs") {
        const rows = await db().collection("audit_logs").limit(200).get();
        if (rows.empty) await checkpoint({phase: "done"});
        else {
          const batch = db().batch(); for (const row of rows.docs) batch.delete(row.ref); await batch.commit(); await checkpoint({processed: FieldValue.increment(rows.size)});
        }
      } else if (saved.phase === "allData") {
        const collections = await db().listCollections();
        const candidates = collections.filter((c) => !["admins", "admin_ids", "atlas_trash_control", "atlas_maintenance_control", "atlas_maintenance_status"].includes(c.id));
        let removed = false;
        for (const collection of candidates) {
          let query = collection.orderBy("__name__").limit(100);
          // Keep all live administrator user documents and their child collections.
          if (collection.id === "users" && saved.userCursor) query = query.startAfter(saved.userCursor);
          const rows = await query.get();
          const targets = rows.docs.filter((row) => collection.id !== "users" || !protectedUids.has(row.id));
          if (rows.empty) {
            const missing = (await collection.listDocuments()).filter((ref) => collection.id !== "users" || !protectedUids.has(ref.id)).slice(0, 80);
            for (const ref of missing) {
              await deleteTree(ref); removed = true;
            }
          }
          for (const row of targets) {
            await deleteTree(row.ref); removed = true;
          }
          if (collection.id === "users" && rows.size) {
            await checkpoint({userCursor: rows.docs[rows.size - 1].id}); removed = true;
          }
          if (removed) {
            await checkpoint({processed: FieldValue.increment(targets.length)}); break;
          }
        }
        if (!removed) await checkpoint({phase: "adminMappings"});
      } else if (saved.phase === "adminMappings") {
        // Trashed admin mappings are not protected by the live admins/users sets.
        const mappings = await db().collection("admin_ids").get();
        for (const row of mappings.docs) if (!protectedUids.has(String(row.get("uid")))) await deleteTree(row.ref);
        await checkpoint({phase: "auth"});
      } else if (saved.phase === "auth") {
        const page = await getAuth().listUsers(500, saved.authToken || undefined);
        const targets = page.users.filter((u) => !protectedUids.has(u.uid)).map((u) => u.uid);
        if (targets.length) {
          const result = await getAuth().deleteUsers(targets); if (result.failureCount) throw new HttpsError("unavailable", "Some Authentication accounts could not be deleted. Retry safely.");
        }
        await checkpoint({authDeleted: FieldValue.increment(targets.length), authToken: page.pageToken || FieldValue.delete(), phase: page.pageToken ? "auth" : "storage"});
      } else if (saved.phase === "storage") {
        const done = await cleanupEntityFiles(job, scope, deadline);
        if (done) await checkpoint({phase: "done"});
      } else if (saved.phase === "done") {
        await db().runTransaction(async (tx) => {
          const lock = await tx.get(lockRef()); if (lock.get("nonce") !== nonce) throw new HttpsError("aborted", "Processing lock changed.");
          tx.update(job, {status: "complete", completedAt: now(), updatedAt: now(), lastError: FieldValue.delete()}); tx.delete(stateRef()); tx.delete(publicStateRef());
        });
        return {success: true, complete: true};
      } else throw new HttpsError("internal", "Unrecognized maintenance stage.");
    }
    await checkpoint({status: "paused"});
    return {success: true, complete: false};
  } catch (error) {
    await checkpoint({status: "paused", lastError: error instanceof Error ? error.message.slice(0, 400) : "Retry this maintenance action."});
    throw error;
  } finally {
    await db().runTransaction(async (tx) => {
      const lock = await tx.get(lockRef()); if (lock.get("nonce") === nonce) tx.delete(lockRef());
    });
  }
}
export const manageAtlasMaintenance = onCall({region: "asia-southeast1", timeoutSeconds: 540, memory: "256MiB", cpu: "gcf_gen1", maxInstances: 1, concurrency: 1}, async (request) => {
  if (!request.auth) throw new HttpsError("unauthenticated", "Sign in before opening maintenance.");
  if (request.data?.confirmation !== "i understand") throw new HttpsError("failed-precondition", "Type i understand to confirm permanent deletion.");
  return runMaintenance(request.data?.scope, request.data?.jobId, request.auth.uid, request.data?.jobOwnerUid ?? request.auth.uid);
});
