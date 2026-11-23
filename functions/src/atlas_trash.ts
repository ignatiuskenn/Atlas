/* eslint-disable require-jsdoc, valid-jsdoc, max-len */
import "./global_options";
import {assertMaintenanceAvailable} from "./maintenance_access";
import {createHash, randomUUID} from "node:crypto";
import {getAuth} from "firebase-admin/auth";
import {getFirestore, FieldValue, Timestamp, DocumentReference, DocumentSnapshot, Query, Transaction} from "firebase-admin/firestore";
import {getStorage} from "firebase-admin/storage";
import {HttpsError, onCall, CallableRequest} from "firebase-functions/v2/https";

type Data = Record<string, any>; // eslint-disable-line @typescript-eslint/no-explicit-any
type Kind = "student" | "event" | "admin";
type Action = "trash" | "restore" | "purge";
interface Actor {uid: string; role: string; name: string; adminId: string;}
export interface Context {nonce: string; kind: Kind; id: string; actor: Actor; root: DocumentReference; permanent?: boolean;}
const db = () => getFirestore();
const now = () => FieldValue.serverTimestamp();
const control = () => db().doc("atlas_trash_control/operation");
const statuses = ["absent", "present", "inOnly", "outOnly", "excused"];
const key = (path: string) => createHash("sha256").update(path).digest("hex");
const rootFor = (kind: Kind, id: string) => db().collection(kind === "student" ? "trashed_students" : kind === "admin" ? "trashed_admins" : "trashed_events").doc(id);
const activeFor = (kind: Kind, id: string) => db().collection(kind === "student" ? "students" : kind === "admin" ? "admins" : "events").doc(id);
function idText(value: unknown): string {
  if (typeof value !== "string" || !value.trim() || value.length > 200 || value.includes("/") || [".", ".."].includes(value)) throw new HttpsError("invalid-argument", "A valid record ID is required.");
  return value.trim();
}
function numeric(value: unknown): number {
  return typeof value === "number" && Number.isFinite(value) && value >= 0 ? value : 0;
}
function status(data: Data): string {
  const value = String(data.appliedStatus ?? data.attendanceStatus ?? "");
  const found = statuses.find((s) => s.toLowerCase() === value.toLowerCase());
  if (!found) throw new HttpsError("failed-precondition", "An attendance record has an invalid status. Correct it before moving this item to trash.");
  return found;
}
function points(data: Data): number {
  return numeric(data.appliedServicePoints ?? data.servicePoints);
}
function counters(data: Data, row: Data, direction: number, event: boolean): Data {
  const field = event ? (statuses.find((s) => s.toLowerCase() === String(row.attendanceStatus ?? row.appliedStatus).toLowerCase()) ?? status(row)) : status(row);
  return {[field]: Math.max(0, numeric(data[field]) + direction), [event ? "totalServicePoints" : "servicingPoints"]: Math.max(0, numeric(data[event ? "totalServicePoints" : "servicingPoints"]) + direction * points(row)), ...(event ? {attendanceCount: Math.max(0, numeric(data.attendanceCount) + direction)} : {}), updatedAt: now()};
}
const zeroCounters = (event: boolean): Data => ({...Object.fromEntries(statuses.map((s) => [s, 0])), ...(event ? {attendanceCount: 0, totalServicePoints: 0} : {servicingPoints: 0})});
export async function authorize(uid: string, privileged: boolean): Promise<Actor> {
  const [user, admin] = await db().getAll(db().doc(`users/${uid}`), db().doc(`admins/${uid}`));
  const role = user.get("role");
  if (!user.exists || !admin.exists || user.get("isActive") !== true || admin.get("isActive") !== true || admin.get("role") !== role || !["admin", "superAdmin"].includes(role) || (privileged && role !== "superAdmin")) throw new HttpsError("permission-denied", privileged ? "Only an active super admin can restore or permanently delete trash." : "An active administrator account is required.");
  const profile = admin.data()!;
  return {uid, role, name: String(profile.fullName ?? profile.displayName ?? [profile.firstName, profile.middleName, profile.lastName].filter(Boolean).join(" ") ?? uid), adminId: String(profile.adminId ?? profile.accountId ?? "")};
}
export async function fenced(tx: Transaction, ctx: Context): Promise<void> {
  const lease = await tx.get(control());
  if (lease.get("nonce") !== ctx.nonce) throw new HttpsError("aborted", "This operation lost its processing lock. Retry safely.");
}
async function touch(ctx: Context, changes: Data): Promise<void> {
  await db().runTransaction(async (tx) => {
    await fenced(tx, ctx); tx.update(ctx.root, {...changes, updatedAt: now()});
  });
}
async function audit(ctx: Context, action: Action, source: Data): Promise<void> {
  await db().runTransaction(async (tx) => {
    await fenced(tx, ctx);
    tx.set(db().doc(`audit_logs/trash_${source.cycleId}_${action}`), {action: `${action === "trash" ? "Moved to trash" : action === "restore" ? "Restored from trash" : "Permanently deleted from trash"}: ${ctx.kind} ${source.name ?? source.studentId ?? ctx.id}.`, actionType: `${ctx.kind}${action === "trash" ? "Trashed" : action === "restore" ? "Restored" : "PermanentlyDeleted"}`, targetUid: ctx.kind !== "event" ? ctx.id : null, eventId: ctx.kind === "event" ? ctx.id : null, performedBy: ctx.actor.uid, performedByName: ctx.actor.name, performedByAdminId: ctx.actor.adminId, createdAt: now()});
  });
}
async function eachQuery(query: Query, apply: (doc: DocumentSnapshot) => Promise<void>): Promise<void> {
  // Removing a processed document makes the first page a resumable cursor.
  for (;;) {
    const page = await query.limit(80).get();
    if (page.empty) return;
    for (let offset = 0; offset < page.docs.length; offset += 4) await Promise.all(page.docs.slice(offset, offset + 4).map(apply));
  }
}
function bindings(data: Data, fallback: {uid?: string; eventId?: string}): Data {
  return {uid: fallback.uid ?? String(data.uid ?? data.studentUid ?? ""), eventId: fallback.eventId ?? String(data.eventId ?? "")};
}
async function archiveDocument(ctx: Context, ref: DocumentReference, bound: {uid?: string; eventId?: string}): Promise<void> {
  // Preserve arbitrary child collections too; never delete just their parent.
  for (const collection of await ref.listCollections()) await eachQuery(collection, (doc) => archiveDocument(ctx, doc.ref, bound));
  await db().runTransaction(async (tx) => {
    await fenced(tx, ctx);
    const [doc, archived] = await tx.getAll(ref, db().doc(`trashed_documents/${key(ref.path)}`));
    if (!doc.exists) return;
    if (archived.exists) throw new HttpsError("failed-precondition", `A trash archive already exists for ${ref.path}.`);
    const data = doc.data()!;
    const owned = bindings(data, bound);
    if (!owned.uid && typeof data.studentId === "string" && data.studentId) {
      const mapping = await tx.get(db().doc(`student_ids/${data.studentId.toUpperCase()}`));
      owned.uid = String(mapping.get("studentRecordId") ?? mapping.get("uid") ?? "");
    }
    if (owned.uid) {
      const account = await tx.get(db().doc(`users/${owned.uid}`));
      owned.uid = account.get("studentRecordId") ?? owned.uid;
    }
    tx.create(archived.ref, {originalPath: ref.path, data, ...owned, archivedAt: now()});
    tx.delete(ref);
  });
}
export async function archiveAttendance(ctx: Context, ref: DocumentReference): Promise<void> {
  const eventRef = ref.parent.parent;
  if (!eventRef || eventRef.parent.id !== "events") throw new HttpsError("failed-precondition", "Invalid attendance path.");
  await db().runTransaction(async (tx) => {
    await fenced(tx, ctx);
    const archive = db().doc(`trashed_attendance/${key(ref.path)}`);
    const [record, prior, event] = await tx.getAll(ref, archive, eventRef);
    if (!record.exists) return;
    if (prior.exists) throw new HttpsError("failed-precondition", "Attendance exists both in trash and the live event. Correct the conflict before retrying.");
    if (!ctx.permanent && event.get("attendancePhase") === "finalizing") throw new HttpsError("failed-precondition", "An affected event is closing. Wait for it to finish, then retry the trash operation.");
    const row = record.data()!;
    const studentId = String(row.studentId ?? ref.id).toUpperCase();
    let uid = String(row.studentRecordId ?? "");
    if (!uid) {
      const mapping = await tx.get(db().doc(`student_ids/${studentId}`)); uid = String(mapping.get("studentRecordId") ?? mapping.get("uid") ?? "");
    }
    if (!uid || !studentId) throw new HttpsError("failed-precondition", "Attendance has no matching student identity.");
    if (ctx.kind === "student" && uid !== ctx.id) throw new HttpsError("failed-precondition", "An attendance record belongs to another student.");
    const studentRef = db().doc(`students/${uid}`);
    const student = await tx.get(studentRef);
    status(row);
    if (student.exists && !(ctx.kind === "student" && uid === ctx.id) && row.studentTotalsApplied !== false) tx.update(studentRef, counters(student.data()!, row, -1, false));
    if (event.exists && !(ctx.kind === "event" && eventRef.id === ctx.id) && event.get("status") === "closed") tx.update(eventRef, counters(event.data()!, row, -1, true));
    tx.create(archive, {originalPath: ref.path, data: row, uid, studentId, eventId: eventRef.id, archivedAt: now()});
    tx.delete(ref);
  });
}
async function related(ctx: Context, collection: string, field: string, value: string): Promise<void> {
  await eachQuery(db().collection(collection).where(field, "==", value), (doc) => archiveDocument(ctx, doc.ref, ctx.kind === "student" ? {uid: ctx.id} : {eventId: ctx.id}));
}
async function assertNoDuplicates(records: DocumentSnapshot[]): Promise<void> {
  const keys = new Set<string>();
  for (const doc of records) {
    const identity = `${doc.ref.parent.parent?.id}/${String(doc.get("studentId") ?? doc.id).toUpperCase()}`;
    if (keys.has(identity)) throw new HttpsError("failed-precondition", "Duplicate attendance exists for the same event and student. Resolve it before using trash.");
    keys.add(identity);
  }
}
function studentAuth(source: Data): string | null {
  if (source.originalProfile?.registrationStatus === "unregistered") return null;
  return source.originalProfile?.uid || source.originalUser?.uid || source.uid || null;
}
async function trashStudent(ctx: Context, expectedStudentId: string): Promise<void> {
  let existing = await ctx.root.get();
  if (!existing.exists) {
    const profile = await activeFor("student", ctx.id).get();
    if (!profile.exists) throw new HttpsError("not-found", "The student roster record was not found.");
    const authUid = profile.get("registrationStatus") === "unregistered" ? null : String(profile.get("uid") || ctx.id);
    const accountId = authUid || ctx.id;
    const refs = [profile.ref, db().doc(`users/${accountId}`), db().doc(`student_private/${accountId}`), db().doc(`registration_faces/${accountId}`)];
    const [latestProfile, user, privateDoc, faces] = await db().getAll(...refs);
    if (authUid && (!user.exists || user.get("role") !== "student")) throw new HttpsError("failed-precondition", "The linked student account is missing.");
    const studentId = String(latestProfile.get("studentId") ?? "").toUpperCase();
    if (expectedStudentId && studentId !== expectedStudentId) throw new HttpsError("failed-precondition", "The Student ID changed. Refresh first.");
    const [mapping, eligible] = await db().getAll(db().doc(`student_ids/${studentId}`), db().doc(`eligible_students/${studentId}`));
    if (!studentId || (mapping.exists && String(mapping.get("studentRecordId") ?? mapping.get("uid")) !== ctx.id)) throw new HttpsError("failed-precondition", "The roster identity does not match its Student ID.");
    let disabled = true;
    if (authUid) {
      try {
        disabled = (await getAuth().getUser(authUid)).disabled;
      } catch (error) {
        if (!ctx.permanent || (error as {code?: string}).code !== "auth/user-not-found") throw error;
      }
    }
    await db().runTransaction(async (tx) => {
      await fenced(tx, ctx);
      const latest = await tx.getAll(...refs, ctx.root, mapping.ref, eligible.ref);
      if (latest[4].exists || !latest[0].updateTime?.isEqual(latestProfile.updateTime!)) throw new HttpsError("aborted", "Student data changed. Retry.");
      tx.create(ctx.root, {uid: ctx.id, authUid, studentId, name: [latestProfile.get("firstName"), latestProfile.get("middleName"), latestProfile.get("lastName")].filter(Boolean).join(" "), state: "trashing", cycleId: randomUUID(), deletedBy: ctx.actor.uid, deletedAt: now(), updatedAt: now(), authOriginallyDisabled: disabled, originalProfile: latestProfile.data(), originalUser: authUid ? user.data() : null, originalPrivate: privateDoc.data() ?? null, originalFaces: faces.data() ?? null, originalMapping: mapping.data() ?? null, originalEligible: eligible.data() ?? null});
      tx.update(profile.ref, {accountStatus: "deleting", isActive: false, updatedAt: now()});
      if (authUid) tx.update(user.ref, {isActive: false, updatedAt: now()});
    });
    existing = await ctx.root.get();
  }
  const source = existing.data()!;
  if (source.state === "trashed") return;
  if (source.state !== "trashing") throw new HttpsError("failed-precondition", "Finish the pending trash operation first.");
  const authUid = studentAuth(source);
  if (authUid) {
    try {
      await getAuth().updateUser(authUid, {disabled: true}); await getAuth().revokeRefreshTokens(authUid);
    } catch (error) {
      if (!ctx.permanent || (error as {code?: string}).code !== "auth/user-not-found") throw error;
    }
  }
  const all = new Map<string, DocumentSnapshot>();
  for (const [field, value] of [["studentRecordId", ctx.id], ["uid", authUid || ctx.id], ["studentId", source.studentId]]) {
    const rows = await db().collectionGroup("attendance").where(field, "==", value).get();
    for (const row of rows.docs) if (row.ref.parent.parent?.parent.id === "events") all.set(row.ref.path, row);
  }
  await assertNoDuplicates([...all.values()]);
  for (const row of all.values()) await archiveAttendance(ctx, row.ref);
  for (const collection of ["attendanceClosures", "excuseLetters", "offlineAttendanceRequests", "attendanceSubmissions", "notifications", "excuses", "attendanceCounterShards"]) {
    for (const [field, value] of [["uid", authUid || ctx.id], ["studentUid", authUid || ctx.id], ["studentId", source.studentId]]) await related(ctx, collection, field, value);
  }
  if (authUid) await archiveDocument(ctx, db().doc(`face_change_requests/${authUid}`), {uid: ctx.id});
  for (const field of ["uid", "studentUid", "studentId"]) {
    const rows = await db().collectionGroup("excuses").where(field, "==", field === "studentId" ? source.studentId : authUid || ctx.id).get();
    for (const row of rows.docs) await archiveDocument(ctx, row.ref, {uid: ctx.id});
  }
  for (const ref of [activeFor("student", ctx.id), ...authUid ? ["users", "student_private", "registration_faces"].map((c) => db().collection(c).doc(authUid)) : []]) {
    for (const child of await ref.listCollections()) await eachQuery(child, (doc) => archiveDocument(ctx, doc.ref, {uid: ctx.id}));
  }
  await audit(ctx, "trash", source);
  await db().runTransaction(async (tx) => {
    await fenced(tx, ctx);
    tx.delete(activeFor("student", ctx.id));
    if (authUid) for (const c of ["users", "student_private", "registration_faces"]) tx.delete(db().collection(c).doc(authUid));
    tx.set(db().doc(`student_ids/${source.studentId}`), {...source.originalMapping, uid: authUid, studentRecordId: ctx.id, studentId: source.studentId, trashed: true});
    tx.set(db().doc(`eligible_students/${source.studentId}`), {...source.originalEligible, studentId: source.studentId, claimedBy: authUid, isActive: false, trashed: true});
    tx.update(ctx.root, {state: "trashed", authDisabled: true, updatedAt: now(), lastError: FieldValue.delete()});
  });
}
async function trashEvent(ctx: Context): Promise<void> {
  let snapshot = await ctx.root.get();
  if (!snapshot.exists) {
    await db().runTransaction(async (tx) => {
      await fenced(tx, ctx);
      const event = await tx.get(activeFor("event", ctx.id));
      if (!event.exists) throw new HttpsError("not-found", "The event was not found.");
      if (!ctx.permanent && (event.get("attendancePhase") === "finalizing" || event.get("status") === "deleting")) throw new HttpsError("failed-precondition", "Finish event finalization or the previous deletion before moving this event to trash.");
      tx.create(ctx.root, {eventId: ctx.id, eventCode: event.get("eventCode") ?? "", name: event.get("eventName") ?? ctx.id, state: "trashing", cycleId: randomUUID(), deletedBy: ctx.actor.uid, deletedAt: now(), updatedAt: now(), originalEvent: event.data()});
      tx.update(event.ref, {status: "deleting", attendancePhase: "closed", updatedAt: now()});
    });
    snapshot = await ctx.root.get();
  }
  const source = snapshot.data()!;
  if (source.state === "trashed") return;
  if (source.state !== "trashing") throw new HttpsError("failed-precondition", "Finish the pending restore or permanent deletion first.");
  const ref = activeFor("event", ctx.id);
  const records = await ref.collection("attendance").get();
  await assertNoDuplicates(records.docs);
  for (let offset = 0; offset < records.size; offset += 4) await Promise.all(records.docs.slice(offset, offset + 4).map((row) => archiveAttendance(ctx, row.ref)));
  for (const child of await ref.listCollections()) if (child.id !== "attendance") await eachQuery(child, (doc) => archiveDocument(ctx, doc.ref, {eventId: ctx.id}));
  for (const collection of ["attendanceClosures", "excuseLetters", "offlineAttendanceRequests", "attendanceSubmissions", "notifications", "excuses", "attendanceCounterShards"]) await related(ctx, collection, "eventId", ctx.id);
  await audit(ctx, "trash", source);
  await db().runTransaction(async (tx) => {
    await fenced(tx, ctx); tx.delete(ref); tx.update(ctx.root, {state: "trashed", updatedAt: now(), lastError: FieldValue.delete()});
  });
}
async function restoreAttendance(ctx: Context, archive: DocumentReference): Promise<void> {
  await db().runTransaction(async (tx) => {
    await fenced(tx, ctx);
    const archived = await tx.get(archive);
    if (!archived.exists) return;
    const row = archived.data()!;
    const studentRef = db().doc(`students/${row.uid}`); const eventRef = db().doc(`events/${row.eventId}`); const ref = db().doc(row.originalPath);
    const [student, event, studentTrash, eventTrash, live] = await tx.getAll(studentRef, eventRef, rootFor("student", row.uid), rootFor("event", row.eventId), ref);
    const blocked = (trash: DocumentSnapshot, kind: Kind, id: string) => trash.exists && !(ctx.kind === kind && ctx.id === id && trash.get("state") === "restoring");
    if (blocked(studentTrash, "student", row.uid) || blocked(eventTrash, "event", row.eventId)) return;
    if (!student.exists || !event.exists) throw new HttpsError("failed-precondition", "An attendance archive has a missing student or event. Restore its parent records first.");
    if (!ctx.permanent && event.get("attendancePhase") === "finalizing") throw new HttpsError("failed-precondition", "An affected event is closing. Retry restoration after closure finishes.");
    if (live.exists) throw new HttpsError("already-exists", "Live attendance conflicts with the archived copy. No archived data was overwritten.");
    let data = row.data;
    const effectiveEvent = eventTrash.exists ? eventTrash.get("originalEvent") : event.data();
    if (effectiveEvent.status === "closed" && (data.pointsFinalized !== true || status(data) === "excused")) {
      const perSignature = numeric(effectiveEvent.pointsPerSignature);
      if (perSignature <= 0) throw new HttpsError("failed-precondition", "The event has invalid points per signature.");
      let nextStatus = status(data);
      const noSignOut = effectiveEvent.noSignOut === true;
      const complete = noSignOut && nextStatus === "inOnly";
      if (complete) nextStatus = "present";
      const charged = nextStatus === "present" ? 0 : nextStatus === "excused" ? (noSignOut ? Math.round(perSignature / 2) : Math.round(perSignature)) : nextStatus === "absent" && !noSignOut ? perSignature * 2 : perSignature;
      data = {...data, attendanceStatus: nextStatus, appliedStatus: nextStatus, servicePoints: charged, appliedServicePoints: charged, pointsFinalized: true, pointsFinalizedAt: now(), ...(complete ? {manualStatus: null, creditedTimeOut: true} : {})};
    }
    if (String(student.get("studentId")).toUpperCase() !== row.studentId) throw new HttpsError("failed-precondition", "The Student ID no longer matches the archive.");
    if (data.studentTotalsApplied !== false) tx.update(studentRef, counters(student.data()!, data, 1, false));
    if (effectiveEvent.status === "closed" && !(ctx.kind === "event" && ctx.id === row.eventId)) tx.update(eventRef, counters(event.data()!, data, 1, true));
    tx.create(ref, data);
    tx.delete(archive);
  });
}
async function restoreDocument(ctx: Context, archive: DocumentReference): Promise<void> {
  await db().runTransaction(async (tx) => {
    await fenced(tx, ctx);
    const archived = await tx.get(archive);
    if (!archived.exists) return;
    const row = archived.data()!;
    const refs = [row.uid ? rootFor("student", row.uid) : null, row.eventId ? rootFor("event", row.eventId) : null].filter((r): r is DocumentReference => r !== null);
    const trash = refs.length ? await tx.getAll(...refs) : [];
    if (trash.some((item) => item.exists && !(item.ref.path === ctx.root.path && item.get("state") === "restoring"))) return;
    const ref = db().doc(row.originalPath);
    const live = await tx.get(ref);
    if (live.exists) throw new HttpsError("already-exists", `Live data conflicts with the archived ${ref.parent.id} document.`);
    // Upload reservations are receipts, not new uploads: never resurrect a live lease.
    tx.create(ref, ref.parent.id === "attendanceSubmissions" && row.data.state === "pending" ? {...row.data, state: "cancelled"} : row.data);
    tx.delete(archive);
  });
}
async function restore(ctx: Context): Promise<void> {
  const snapshot = await ctx.root.get();
  if (!snapshot.exists) {
    if ((await activeFor(ctx.kind, ctx.id).get()).exists) return;
    throw new HttpsError("not-found", "This item is not in trash.");
  }
  const source = snapshot.data()!;
  const accountId = ctx.kind === "student" ? studentAuth(source) : ctx.id;
  if (!["trashed", "restoring"].includes(source.state)) throw new HttpsError("failed-precondition", "Finish the pending trash operation before restoring it.");
  if (ctx.kind === "student") {
    try {
      if (accountId) await getAuth().getUser(accountId!);
    } catch {
      throw new HttpsError("failed-precondition", "The original Auth account is missing and cannot be restored.");
    }
    if (accountId) await getAuth().updateUser(accountId!, {disabled: true});
  }
  await db().runTransaction(async (tx) => {
    await fenced(tx, ctx);
    const current = await tx.get(ctx.root);
    if (current.get("state") === "restoring") return;
    const active = await tx.get(activeFor(ctx.kind, ctx.id));
    if (active.exists) throw new HttpsError("already-exists", "A live record already uses this identity.");
    if (ctx.kind === "student") {
      const [user, mapping, eligible, privateDoc, face] = await tx.getAll(db().doc(`users/${accountId || ctx.id}`), db().doc(`student_ids/${source.studentId}`), db().doc(`eligible_students/${source.studentId}`), db().doc(`student_private/${accountId || ctx.id}`), db().doc(`registration_faces/${accountId || ctx.id}`));
      if (user.exists || privateDoc.exists || face.exists || (mapping.exists && (mapping.get("studentRecordId") ?? mapping.get("uid")) !== ctx.id) || (eligible.exists && (eligible.get("trashed") !== true || eligible.get("claimedBy") !== accountId))) throw new HttpsError("already-exists", "A profile, Student ID, or eligibility record conflicts with restoration.");
      tx.create(active.ref, {...source.originalProfile, ...zeroCounters(false), accountStatus: "deleting", isActive: false, updatedAt: now()});
      if (accountId) tx.create(user.ref, {...source.originalUser, isActive: false, updatedAt: now()});
      if (source.originalPrivate) tx.create(privateDoc.ref, source.originalPrivate);
      if (source.originalFaces) tx.create(face.ref, source.originalFaces);
      if (source.originalEligible) tx.set(eligible.ref, {...source.originalEligible, trashed: true});
      tx.set(mapping.ref, {...source.originalMapping, uid: accountId, studentRecordId: ctx.id, studentId: source.studentId, trashed: true});
    } else {
      const eventCode = source.originalEvent.eventCode;
      if (eventCode) {
        const mapping = await tx.get(db().doc(`event_codes/${eventCode}`)); if (mapping.exists && mapping.get("eventId") !== ctx.id) throw new HttpsError("already-exists", "The Event ID belongs to another event.");
      }
      tx.create(active.ref, {...source.originalEvent, ...zeroCounters(true), status: "deleting", attendancePhase: "closed", updatedAt: now()});
    }
    tx.update(ctx.root, {state: "restoring", updatedAt: now(), lastActionBy: ctx.actor.uid});
  });
  // Query one stable snapshot: blocked rows remain archived until the other
  // entity is restored. Re-querying the first page would loop on blocked rows.
  const field = ctx.kind === "event" ? "eventId" : "uid";
  const attendance = await db().collection("trashed_attendance").where(field, "==", ctx.id).get();
  for (const row of attendance.docs) await restoreAttendance(ctx, row.ref);
  const documents = await db().collection("trashed_documents").where(field, "==", ctx.id).get();
  for (const row of documents.docs) await restoreDocument(ctx, row.ref);
  await audit(ctx, "restore", source);
  await db().runTransaction(async (tx) => {
    await fenced(tx, ctx);
    const active = await tx.get(activeFor(ctx.kind, ctx.id));
    if (!active.exists) throw new HttpsError("failed-precondition", "The restored parent disappeared.");
    let values = Object.fromEntries([...statuses, ...(ctx.kind === "student" ? ["servicingPoints"] : ["attendanceCount", "totalServicePoints"])].map((field) => [field, numeric(active.get(field))]));
    if (ctx.kind === "event") {
      values = zeroCounters(true);
      if (source.originalEvent.status === "closed") {
        const records = await tx.get(active.ref.collection("attendance"));
        for (const record of records.docs) {
          const row = record.data();
          const field = statuses.find((s) => s.toLowerCase() === String(row.attendanceStatus ?? row.appliedStatus).toLowerCase()) ?? status(row);
          values[field] += 1;
          values.attendanceCount += 1;
          values.totalServicePoints += points(row);
        }
      }
    }
    if (ctx.kind === "student") {
      tx.set(active.ref, {...source.originalProfile, ...values, accountStatus: "deleting", isActive: false, updatedAt: now()});
      if (accountId) tx.set(db().doc(`users/${accountId || ctx.id}`), {...source.originalUser, isActive: false, updatedAt: now()});
      // Keep the receipt until the Auth re-enable operation is acknowledged.
      tx.update(ctx.root, {state: "restoring", dataRestored: true, updatedAt: now()});
    } else {
      tx.set(active.ref, {...source.originalEvent, ...values, updatedAt: now()});
      tx.delete(ctx.root);
    }
  });
  if (ctx.kind === "student") {
    if (accountId) await getAuth().updateUser(accountId!, {disabled: source.authOriginallyDisabled === true});
    if (accountId) await getAuth().revokeRefreshTokens(accountId!);
    await db().runTransaction(async (tx) => {
      await fenced(tx, ctx);
      const profile = await tx.get(activeFor("student", ctx.id));
      const values = Object.fromEntries([...statuses, "servicingPoints"].map((field) => [field, numeric(profile.get(field))]));
      tx.set(profile.ref, {...source.originalProfile, ...values, updatedAt: now()});
      if (accountId) tx.set(db().doc(`users/${accountId || ctx.id}`), {...source.originalUser, updatedAt: now()});
      tx.set(db().doc(`student_ids/${source.studentId}`), {...source.originalMapping, uid: accountId, studentRecordId: ctx.id, studentId: source.studentId});
      if (source.originalEligible) tx.set(db().doc(`eligible_students/${source.studentId}`), source.originalEligible);
      else tx.delete(db().doc(`eligible_students/${source.studentId}`));
      tx.delete(ctx.root);
    });
  }
}
async function removeArchivedFile(row: Data): Promise<void> {
  const path = row.data?.storagePath;
  if (typeof path !== "string" || !path.startsWith("excuse_letters/") || !path.split("/").includes(row.data?.uid || row.uid)) return;
  if (!(await db().collection("excuseLetters").where("storagePath", "==", path).limit(1).get()).empty) return;
  await getStorage().bucket().file(path).delete({ignoreNotFound: true});
}
async function purge(ctx: Context): Promise<void> {
  const snapshot = await ctx.root.get();
  if (!snapshot.exists) {
    if ((await activeFor(ctx.kind, ctx.id).get()).exists) throw new HttpsError("failed-precondition", "Move the live item to trash before permanent deletion.");
    return;
  }
  const source = snapshot.data()!;
  if (!["trashed", "purging"].includes(source.state)) throw new HttpsError("failed-precondition", "Finish the pending trash or restore operation first.");
  await touch(ctx, {state: "purging"});
  const authId = ctx.kind === "student" ? studentAuth(source) : ctx.kind === "admin" ? ctx.id : null;
  if (authId) {
    try {
      await getAuth().deleteUser(authId);
    } catch (error) {
      if ((error as {code?: string}).code !== "auth/user-not-found") throw error;
    }
  }
  const field = ctx.kind === "event" ? "eventId" : "uid";
  for (const collection of ["trashed_attendance", "trashed_documents"]) {
    await eachQuery(db().collection(collection).where(field, "==", ctx.id), async (row) => {
      if (collection === "trashed_documents") await removeArchivedFile(row.data()!);
      await db().runTransaction(async (tx) => {
        await fenced(tx, ctx); tx.delete(row.ref);
      });
    });
  }
  await audit(ctx, "purge", source);
  await db().runTransaction(async (tx) => {
    await fenced(tx, ctx);
    if (ctx.kind === "student") {
      const ref = db().doc(`student_ids/${source.studentId}`);
      const [mapping, eligible] = await tx.getAll(ref, db().doc(`eligible_students/${source.studentId}`));
      if (mapping.exists && (mapping.get("studentRecordId") ?? mapping.get("uid")) !== ctx.id) throw new HttpsError("failed-precondition", "The Student ID mapping changed.");
      if (mapping.exists) tx.delete(ref);
      if (eligible.exists && eligible.get("trashed") === true && eligible.get("claimedBy") === studentAuth(source)) tx.delete(eligible.ref);
    }
    if (ctx.kind === "admin") {
      const mapping = await tx.get(db().doc(`admin_ids/${source.adminId}`));
      if (mapping.exists && (mapping.get("studentRecordId") ?? mapping.get("uid")) !== ctx.id) throw new HttpsError("failed-precondition", "The Admin ID mapping changed.");
      if (mapping.exists) tx.delete(mapping.ref);
    }
    // Public event-code mappings and sequence are intentionally never reused.
    tx.delete(ctx.root);
  });
}

async function trashAdmin(ctx: Context): Promise<void> {
  let root = await ctx.root.get();
  if (!root.exists) {
    const [profile, user] = await db().getAll(db().doc(`admins/${ctx.id}`), db().doc(`users/${ctx.id}`));
    if (ctx.id === ctx.actor.uid || profile.get("role") === "superAdmin" || user.get("role") === "superAdmin") throw new HttpsError("permission-denied", "You cannot delete yourself or a super admin.");
    if (!profile.exists || !user.exists || user.get("role") !== "admin" || profile.get("role") !== "admin") throw new HttpsError("failed-precondition", "A matching administrator account is required.");
    const adminId = String(profile.get("adminId") ?? user.get("accountId") ?? "");
    const mapping = await db().doc(`admin_ids/${idText(adminId)}`).get();
    if (!mapping.exists || mapping.get("uid") !== ctx.id) throw new HttpsError("failed-precondition", "The Admin ID mapping does not match.");
    const account = await getAuth().getUser(ctx.id);
    await db().runTransaction(async (tx) => {
      await fenced(tx, ctx);
      const latest = await tx.getAll(profile.ref, user.ref, mapping.ref, ctx.root);
      if (latest[3].exists || latest.slice(0, 3).some((d, i) => !d.exists || !d.updateTime!.isEqual([profile, user, mapping][i].updateTime!))) throw new HttpsError("aborted", "The administrator changed. Retry.");
      tx.create(ctx.root, {uid: ctx.id, adminId, name: profile.get("fullName") ?? profile.get("displayName") ?? adminId, state: "trashing", cycleId: randomUUID(), deletedBy: ctx.actor.uid, deletedAt: now(), updatedAt: now(), authOriginallyDisabled: account.disabled, originalProfile: profile.data(), originalUser: user.data(), originalMapping: mapping.data()});
      tx.update(profile.ref, {isActive: false, deletionStatus: "trashing", updatedAt: now()});
      tx.update(user.ref, {isActive: false, updatedAt: now()});
    });
    root = await ctx.root.get();
  }
  const source = root.data()!;
  if (source.state === "trashed") return;
  if (source.state !== "trashing") throw new HttpsError("failed-precondition", "Finish the pending restore or purge first.");
  await getAuth().updateUser(ctx.id, {disabled: true});
  await getAuth().revokeRefreshTokens(ctx.id);
  for (const parent of ["admins", "users"]) for (const child of await db().doc(`${parent}/${ctx.id}`).listCollections()) await eachQuery(child, (doc) => archiveDocument(ctx, doc.ref, {uid: ctx.id}));
  await audit(ctx, "trash", source);
  await db().runTransaction(async (tx) => {
    await fenced(tx, ctx);
    tx.delete(db().doc(`admins/${ctx.id}`)); tx.delete(db().doc(`users/${ctx.id}`));
    tx.set(db().doc(`admin_ids/${source.adminId}`), {...source.originalMapping, trashed: true});
    tx.update(ctx.root, {state: "trashed", updatedAt: now(), lastError: FieldValue.delete()});
  });
}
async function restoreAdmin(ctx: Context): Promise<void> {
  const root = await ctx.root.get();
  if (!root.exists) {
    if ((await activeFor("admin", ctx.id).get()).exists) return;
    throw new HttpsError("not-found", "The administrator is not in trash.");
  }
  const source = root.data()!;
  if (!["trashed", "restoring"].includes(source.state)) throw new HttpsError("failed-precondition", "Finish moving the administrator to trash first.");
  if (source.originalUser?.role !== "admin" || source.originalProfile?.role !== "admin") throw new HttpsError("failed-precondition", "Only an ordinary administrator can be restored here.");
  await getAuth().getUser(ctx.id);
  await getAuth().updateUser(ctx.id, {disabled: true});
  await db().runTransaction(async (tx) => {
    await fenced(tx, ctx);
    const [current, profile, user, mapping] = await tx.getAll(ctx.root, activeFor("admin", ctx.id), db().doc(`users/${ctx.id}`), db().doc(`admin_ids/${source.adminId}`));
    if (current.get("state") === "restoring") return;
    if (profile.exists || user.exists || (mapping.exists && mapping.get("uid") !== ctx.id)) throw new HttpsError("already-exists", "A live administrator or Admin ID conflicts with this archive.");
    tx.set(profile.ref, {...source.originalProfile, isActive: false, deletionStatus: "restoring"});
    tx.set(user.ref, {...source.originalUser, isActive: false});
    tx.update(ctx.root, {state: "restoring", updatedAt: now()});
  });
  const children = await db().collection("trashed_documents").where("uid", "==", ctx.id).get();
  for (const row of children.docs) {
    const sourcePath = String(row.get("originalPath"));
    if (!sourcePath.startsWith(`admins/${ctx.id}/`) && !sourcePath.startsWith(`users/${ctx.id}/`)) continue;
    await db().runTransaction(async (tx) => {
      await fenced(tx, ctx);
      const [latest, live] = await tx.getAll(row.ref, db().doc(sourcePath));
      if (!latest.exists) return;
      if (live.exists) throw new HttpsError("already-exists", "A child document conflicts with restoration.");
      tx.create(live.ref, latest.get("data")); tx.delete(latest.ref);
    });
  }
  await audit(ctx, "restore", source);
  await getAuth().updateUser(ctx.id, {disabled: source.authOriginallyDisabled === true});
  await getAuth().revokeRefreshTokens(ctx.id);
  await db().runTransaction(async (tx) => {
    await fenced(tx, ctx);
    const mapping = await tx.get(db().doc(`admin_ids/${source.adminId}`));
    if (mapping.exists && mapping.get("uid") !== ctx.id) throw new HttpsError("already-exists", "The Admin ID is in use.");
    tx.set(activeFor("admin", ctx.id), {...source.originalProfile, updatedAt: now()});
    tx.set(db().doc(`users/${ctx.id}`), {...source.originalUser, updatedAt: now()});
    tx.set(mapping.ref, source.originalMapping); tx.delete(ctx.root);
  });
}

/** Exported for emulator tests and the three thin callable entry points. */
export async function runTrashOperation(action: Action, kind: Kind, id: string, uid: string, studentId = "", maintenanceNonce = ""): Promise<Data> {
  id = idText(id);
  if ((kind === "student" || kind === "admin") && id === uid) throw new HttpsError("failed-precondition", "You cannot trash your own account.");
  const actor = await authorize(uid, action !== "trash" || kind === "admin");
  if (!maintenanceNonce) await assertMaintenanceAvailable();
  const nonce = maintenanceNonce || randomUUID();
  const ctx: Context = {nonce, kind, id, actor, root: rootFor(kind, id), permanent: !!maintenanceNonce};
  if (!maintenanceNonce) {
    await db().runTransaction(async (tx) => {
      const lock = await tx.get(control());
      if (lock.exists && lock.get("leaseUntil") instanceof Timestamp && lock.get("leaseUntil").toMillis() > Date.now()) throw new HttpsError("aborted", "Another trash operation is in progress. Retry after it finishes.");
      tx.set(control(), {nonce, kind, id, actorUid: uid, leaseUntil: Timestamp.fromMillis(Date.now() + 600000)});
    });
  }
  try {
    if (action === "trash") {
      if (kind === "student") await trashStudent(ctx, studentId.toUpperCase()); else if (kind === "admin") await trashAdmin(ctx); else await trashEvent(ctx);
    } else if (action === "restore") {
      if (kind === "admin") await restoreAdmin(ctx); else await restore(ctx);
    } else await purge(ctx);
    return {success: true, action, kind, id, uid: kind === "student" ? id : null, trashed: action === "trash"};
  } catch (error) {
    try {
      if ((await ctx.root.get()).exists) await touch(ctx, {lastError: error instanceof Error ? error.message.slice(0, 500) : "Operation paused. Retry the same action."});
    } catch {/* Preserve the original failure. */}
    throw error;
  } finally {
    if (!maintenanceNonce) {
      await db().runTransaction(async (tx) => {
        const lock = await tx.get(control()); if (lock.get("nonce") === nonce) tx.delete(control());
      });
    }
  }
}
const options = {region: "asia-southeast1", timeoutSeconds: 540, memory: "256MiB" as const, cpu: "gcf_gen1" as const, concurrency: 1, maxInstances: 1};
function caller(request: CallableRequest): string {
  if (!request.auth) throw new HttpsError("unauthenticated", "Sign in before managing trash."); return request.auth.uid;
}
export const deleteStudentAccount = onCall(options, async (request) => {
  const uid = caller(request);
  if (request.data?.trashOnly !== true) throw new HttpsError("failed-precondition", "Update ATLAS to use the restorable trash workflow.");
  return runTrashOperation("trash", "student", idText(request.data?.uid), uid, String(request.data?.studentId ?? ""));
});
export const deleteEvent = onCall(options, async (request) => {
  const uid = caller(request);
  if (request.data?.trashOnly !== true) throw new HttpsError("failed-precondition", "Update ATLAS to use the restorable trash workflow.");
  return runTrashOperation("trash", "event", idText(request.data?.eventId), uid);
});
export const manageAtlasTrash = onCall(options, async (request) => {
  const uid = caller(request); const action = request.data?.action; const kind = request.data?.kind;
  if (!["student", "event", "admin"].includes(kind) || !["trash", "restore", "purge"].includes(action)) throw new HttpsError("invalid-argument", "Choose a student or event and a valid trash action.");
  if (action === "trash" && request.data?.trashOnly !== true) throw new HttpsError("failed-precondition", "Use the restorable trash workflow.");
  if (action === "purge" && request.data?.confirmation !== "i understand") throw new HttpsError("failed-precondition", "Explicit permanent-delete confirmation is required.");
  return runTrashOperation(action, kind, idText(request.data?.id), uid, String(request.data?.studentId ?? ""));
});

export const deleteAdminAccount = onCall(options, async (request) => {
  const uid = caller(request);
  if (request.data?.trashOnly !== true) throw new HttpsError("failed-precondition", "Update ATLAS to use administrator trash.");
  return runTrashOperation("trash", "admin", idText(request.data?.uid), uid);
});
