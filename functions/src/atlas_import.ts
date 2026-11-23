/* eslint-disable require-jsdoc, valid-jsdoc, max-len */
import "./global_options";
import {createHash} from "node:crypto";
import {getFirestore, FieldValue, Timestamp} from "firebase-admin/firestore";
import {HttpsError, onCall} from "firebase-functions/v2/https";
import {authorize} from "./atlas_trash";
import {withMaintenanceWrite} from "./maintenance_access";

type Row = Record<string, unknown>;
const db = () => getFirestore();
const stamp = () => FieldValue.serverTimestamp();
const hash = (s: string) => createHash("sha256").update(s).digest("hex");
const statuses = ["absent", "present", "inOnly", "outOnly", "excused"];
function text(v: unknown, label: string, max = 200): string {
  if (typeof v !== "string" || !v.trim() || v.trim().length > max) throw new HttpsError("invalid-argument", `${label} is required (maximum ${max} characters).`);
  return v.trim();
}
function number(v: unknown, label: string, min: number, max: number): number {
  const n = typeof v === "number" ? v : Number(v);
  if (v === "" || v == null || !Number.isFinite(n) || n < min || n > max) throw new HttpsError("invalid-argument", `Invalid ${label}.`);
  return n;
}
function bool(v: unknown): boolean {
  if (v === true || String(v).toLowerCase() === "true") return true;
  if (v === false || v == null || v === "" || String(v).toLowerCase() === "false") return false;
  throw new HttpsError("invalid-argument", "noSignOut must be true or false.");
}
function time(v: unknown, label: string, required = false): Timestamp | null {
  if (v == null || v === "") {
    if (required) throw new HttpsError("invalid-argument", `${label} is required.`);
    return null;
  }
  if (typeof v !== "string" || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/.test(v) || !Number.isFinite(Date.parse(v))) throw new HttpsError("invalid-argument", `Invalid ${label}; use Philippines date and time.`);
  return Timestamp.fromDate(new Date(v));
}
const numeric = (v: unknown) => typeof v === "number" && Number.isFinite(v) ? v : 0;
const sameTime = (a: unknown, b: Timestamp | null) => a instanceof Timestamp ? b instanceof Timestamp && a.isEqual(b) : (a == null && b == null);
function eventInput(row: Row): Row {
  const key = text(row.importKey, "Import key", 100);
  if (!/^[A-Za-z0-9_-]+$/.test(key)) throw new HttpsError("invalid-argument", "Import key may contain letters, numbers, underscores and hyphens only.");
  const status = text(row.status, "Status").toLowerCase();
  if (!["upcoming", "closed"].includes(status)) throw new HttpsError("invalid-argument", "Import event status must be upcoming or closed.");
  const pps = number(row.pointsPerSignature, "points per signature", 1, 100000);
  if (!Number.isInteger(pps)) throw new HttpsError("invalid-argument", "Points per signature must be a whole number.");
  const start = time(row.startTime, "Start time", true)!;
  const date = time(row.date, "Event date", true)!;
  const closed = time(row.eventClosedAt, "Closing time", status === "closed");
  const started = time(row.eventStartedAt, "Actual start time", status === "closed");
  const cutoff = time(row.signInCutoff, "Sign-in cutoff");
  const out = time(row.outStart, "Sign-out start");
  const noSignOut = bool(row.noSignOut);
  if (closed && started && closed.toMillis() < started.toMillis()) throw new HttpsError("invalid-argument", "Closing time is before actual start.");
  if (cutoff && started && cutoff.toMillis() < started.toMillis()) throw new HttpsError("invalid-argument", "Sign-in cutoff is before actual start.");
  if (cutoff && closed && cutoff.toMillis() > closed.toMillis()) throw new HttpsError("invalid-argument", "Sign-in cutoff is after closing time.");
  if (noSignOut && out) throw new HttpsError("invalid-argument", "A no-sign-out event must leave outStart blank.");
  if (out && (out.toMillis() < (cutoff ?? started ?? start).toMillis() || closed && out.toMillis() > closed.toMillis())) throw new HttpsError("invalid-argument", "Sign-out start is outside the event window.");
  if (status === "upcoming" && (started || closed || cutoff || out)) throw new HttpsError("invalid-argument", "Upcoming events must not have actual attendance-window times.");
  return {importKey: key, eventName: text(row.eventName, "Event name"), description: String(row.description ?? "").slice(0, 5000), date, startTime: start, status, attendancePhase: status === "closed" ? "closed" : "waiting", pointsPerSignature: pps, noSignOut, locationType: "custom", locationName: text(row.locationName, "Location"), latitude: number(row.latitude, "latitude", -90, 90), longitude: number(row.longitude, "longitude", -180, 180), radiusMeters: number(row.radiusMeters, "radius", 1, 5000), ...(started ? {eventStartedAt: started} : {}), signInCutoff: cutoff, outStart: out, eventClosedAt: closed, attendanceFinalized: status === "closed"};
}
async function importEvent(row: Row, uid: string, actor: Row, preview: boolean): Promise<Row> {
  const input = eventInput(row);
  const ref = db().collection("events").doc(`import_${hash(String(input.importKey))}`);
  const signature = hash(JSON.stringify(input));
  const trash = db().collection("trashed_events").doc(ref.id);
  const [existing, archived] = await db().getAll(ref, trash);
  if (archived.exists) throw new HttpsError("failed-precondition", "This imported event is in trash. Restore or permanently delete it before importing that key again.");
  if (existing.exists) {
    if (existing.get("importSignature") !== signature) throw new HttpsError("already-exists", "This import key already belongs to an event with different details. Existing events are not overwritten by import.");
    return {result: "unchanged", label: existing.get("eventCode"), name: input.eventName};
  }
  if (preview) return {result: "create", label: "New EVT code assigned on upload", name: input.eventName};
  return db().runTransaction(async (tx) => {
    const counter = db().doc("event_sequences/events");
    const [prior, sequence, trashed] = await tx.getAll(ref, counter, trash);
    if (trashed.exists) throw new HttpsError("failed-precondition", "This imported event was moved to trash. Restore it before retrying.");
    if (prior.exists) {
      if (prior.get("importSignature") !== signature) throw new HttpsError("already-exists", "Import key changed during upload.");
      return {result: "unchanged", label: prior.get("eventCode")};
    }
    const n = numeric(sequence.get("lastNumber")) + 1;
    const code = `EVT-${String(n).padStart(3, "0")}`;
    const mapping = db().doc(`event_codes/${code}`);
    if ((await tx.get(mapping)).exists) throw new HttpsError("failed-precondition", "Event sequence needs administrator review.");
    tx.set(counter, {lastNumber: n, lastEventId: ref.id, updatedAt: stamp()});
    tx.create(mapping, {eventCode: code, eventId: ref.id, createdAt: stamp()});
    tx.create(ref, {...input, importSignature: signature, eventId: ref.id, eventCode: code, present: 0, absent: 0, inOnly: 0, outOnly: 0, excused: 0, attendanceCount: 0, totalServicePoints: 0, attendanceSummaryVersion: 1, createdBy: uid, createdAt: stamp(), updatedAt: stamp()});
    tx.create(db().collection("audit_logs").doc(), {...actor, performedBy: uid, actionType: "eventImported", eventId: ref.id, action: `Imported event ${input.eventName} (${code}). No automatic historical absences were created.`, createdAt: stamp()});
    return {result: "created", label: code, name: input.eventName};
  });
}
async function importAttendance(row: Row, uid: string, actor: Row, preview: boolean): Promise<Row> {
  const sid = text(row.studentId, "Student ID").toUpperCase();
  const code = text(row.eventCode, "Event ID").toUpperCase();
  if (!/^\d{2}-\d{5}$/.test(sid) || !/^EVT-\d{3,}$/.test(code)) throw new HttpsError("invalid-argument", "Use a valid Student ID and EVT event code.");
  const rawStatus = text(row.attendanceStatus, "Attendance status").toLowerCase();
  const selected = statuses.find((s) => s.toLowerCase() === rawStatus);
  if (!selected) throw new HttpsError("invalid-argument", "Status must be present, absent, inOnly, outOnly or excused.");
  const timeIn = time(row.timeIn, "Time in"); const timeOut = time(row.timeOut, "Time out");
  if (timeIn && timeOut && timeOut.toMillis() < timeIn.toMillis()) throw new HttpsError("invalid-argument", "Time out is before time in.");
  if (selected === "absent" && (timeIn || timeOut) || selected === "inOnly" && timeOut || selected === "outOnly" && timeIn) throw new HttpsError("invalid-argument", "Signature times conflict with the selected status.");
  const maps = await db().getAll(db().doc(`student_ids/${sid}`), db().doc(`event_codes/${code}`));
  const rid = maps[0].get("studentRecordId") ?? maps[0].get("uid");
  const eid = maps[1].get("eventId");
  if (typeof rid !== "string" || !rid || maps[0].get("trashed") === true || typeof eid !== "string" || !eid) throw new HttpsError("not-found", "Student or event is missing or in trash. Prepare the student roster and import events first.");
  const studentRef = db().doc(`students/${rid}`); const eventRef = db().doc(`events/${eid}`); const ref = eventRef.collection("attendance").doc(sid);
  return db().runTransaction(async (tx) => {
    const [student, event, old, studentMap, eventMap] = await tx.getAll(studentRef, eventRef, ref, maps[0].ref, maps[1].ref);
    if (!student.exists || student.get("studentId") !== sid || student.get("accountStatus") === "deleting" || studentMap.get("trashed") === true || (studentMap.get("studentRecordId") ?? studentMap.get("uid")) !== rid || eventMap.get("eventId") !== eid) throw new HttpsError("failed-precondition", "The student or event identity changed. Preview again.");
    if (!event.exists || event.get("eventCode") !== code || event.get("status") !== "closed" || event.get("attendanceFinalized") !== true || event.get("attendancePhase") === "finalizing") throw new HttpsError("failed-precondition", "Attendance import is for finalized closed events only.");
    const noOut = event.get("noSignOut") === true;
    const start = event.get("eventStartedAt"); const end = event.get("eventClosedAt");
    if (!(start instanceof Timestamp) || !(end instanceof Timestamp)) throw new HttpsError("failed-precondition", "The event is missing its actual attendance window.");
    const cutoff = event.get("signInCutoff") instanceof Timestamp ? event.get("signInCutoff") as Timestamp : end;
    const outStart = event.get("outStart") instanceof Timestamp ? event.get("outStart") as Timestamp : start;
    if (timeIn && (timeIn.toMillis() < start.toMillis() || timeIn.toMillis() > cutoff.toMillis())) throw new HttpsError("invalid-argument", "Time in is outside the actual sign-in window.");
    if (timeOut && (noOut || timeOut.toMillis() < outStart.toMillis() || timeOut.toMillis() > end.toMillis())) throw new HttpsError("invalid-argument", "Time out is outside the actual sign-out window.");
    const nextStatus = noOut && selected === "inOnly" ? "present" : selected;
    const pps = numeric(event.get("pointsPerSignature"));
    if (!Number.isInteger(pps) || pps <= 0) throw new HttpsError("failed-precondition", "The event has invalid points per signature.");
    const absentPoints = pps * (noOut ? 1 : 2);
    const nextPoints = nextStatus === "absent" ? absentPoints : nextStatus === "excused" ? Math.floor(absentPoints / 2 + 0.5) : ["inOnly", "outOnly"].includes(nextStatus) ? pps : 0;
    if (old.exists && (old.get("studentId") !== sid ||
      old.get("studentRecordId") && old.get("studentRecordId") !== rid ||
      old.get("uid") && old.get("uid") !== student.get("uid"))) throw new HttpsError("failed-precondition", "Existing attendance belongs to a different student.");
    const oldStatus = old.get("appliedStatus") ?? old.get("attendanceStatus");
    const beforePoints = old.get("studentTotalsApplied") === false ? 0 : numeric(old.get("appliedServicePoints") ?? old.get("servicePoints"));
    if (old.exists && !statuses.includes(oldStatus)) throw new HttpsError("failed-precondition", "Existing attendance status needs administrator repair before import.");
    const unchanged = old.exists && old.get("attendanceStatus") === nextStatus && oldStatus === nextStatus && old.get("studentTotalsApplied") === true && beforePoints === nextPoints && sameTime(old.get("timeIn"), timeIn) && sameTime(old.get("timeOut"), timeOut);
    const label = `${sid} / ${code}`;
    if (preview || unchanged) return {result: unchanged ? "unchanged" : old.exists ? "replace" : "create", label, status: nextStatus, oldStatus: oldStatus ?? null, oldPoints: beforePoints, points: nextPoints};
    const change: Row = {servicingPoints: Math.max(0, numeric(student.get("servicingPoints")) - beforePoints + nextPoints), lastAttendanceEventId: eid, updatedAt: stamp()};
    for (const status of statuses) change[status] = Math.max(0, numeric(student.get(status)) - (old.exists && old.get("studentTotalsApplied") !== false && oldStatus === status ? 1 : 0) + (nextStatus === status ? 1 : 0));
    tx.update(studentRef, change);
    tx.set(ref, {eventId: eid, studentId: sid, studentRecordId: rid, uid: student.get("uid") ?? null, attendanceStatus: nextStatus, manualStatus: nextStatus, manualStatusUpdatedBy: uid, manualStatusUpdatedAt: stamp(), timeIn, timeOut, creditedTimeIn: false, creditedTimeOut: noOut && nextStatus === "present", faceVerified: false, attendanceSource: "maintenance-import", servicePoints: nextPoints, appliedStatus: nextStatus, appliedServicePoints: nextPoints, studentTotalsApplied: true, pointsFinalized: true, pointsFinalizedAt: stamp(), createdAt: old.get("createdAt") ?? stamp(), updatedAt: stamp()}, {merge: true});
    const eventChange: Row = {attendanceCount: Math.max(0, numeric(event.get("attendanceCount")) + (old.exists ? 0 : 1)), totalServicePoints: Math.max(0, numeric(event.get("totalServicePoints")) - (old.exists ? numeric(old.get("servicePoints")) : 0) + nextPoints), updatedAt: stamp()};
    for (const status of statuses) eventChange[status] = Math.max(0, numeric(event.get(status)) - (old.exists && old.get("attendanceStatus") === status ? 1 : 0) + (status === nextStatus ? 1 : 0));
    tx.update(eventRef, eventChange);
    const name = [student.get("firstName"), student.get("lastName")].filter(Boolean).join(" ");
    tx.create(db().collection("audit_logs").doc(), {...actor, performedBy: uid, actionType: "attendanceImported", eventId: eid, studentId: sid, studentRecordId: rid, action: `Imported attendance for ${name} (${sid}) in ${event.get("eventName")} (${code}): ${oldStatus ?? "no record"} to ${nextStatus}, ${beforePoints} to ${nextPoints} service points.`, createdAt: stamp()});
    return {result: old.exists ? "replaced" : "created", label, points: nextPoints};
  });
}
export const manageAtlasImport = onCall({region: "asia-southeast1", timeoutSeconds: 120, memory: "256MiB", maxInstances: 2}, async (request) => {
  const uid = request.auth?.uid;
  if (!uid) throw new HttpsError("unauthenticated", "Sign in again.");
  const actor = await authorize(uid, true);
  const {kind, rows, preview, rowOffset = 0, rowNumbers} = request.data ?? {};
  if (!Number.isInteger(rowOffset) || rowOffset < 0 || rowOffset > 19999) throw new HttpsError("invalid-argument", "Invalid import row offset.");
  if (!["events", "attendance"].includes(kind) || !Array.isArray(rows) || rows.length < 1 || rows.length > 20 || rows.some((r) => !r || typeof r !== "object" || Array.isArray(r))) throw new HttpsError("invalid-argument", "Upload 1–20 valid rows per step.");
  if (rowNumbers !== undefined && (!Array.isArray(rowNumbers) || rowNumbers.length !== rows.length || rowNumbers.some((n: unknown, i: number) => !Number.isInteger(n) || (n as number) < 2 || (n as number) > 1048576 || i > 0 && (n as number) <= rowNumbers[i - 1]))) throw new HttpsError("invalid-argument", "Invalid spreadsheet row numbers.");
  if (preview !== true && request.data?.confirmation !== "apply reviewed import") throw new HttpsError("failed-precondition", "Preview and confirm the import first.");
  return withMaintenanceWrite(uid, async () => {
    const results: Row[] = [];
    const identity: Row = {performedByName: actor.name, performedByAdminId: actor.adminId};
    for (let index = 0; index < rows.length; index++) {
      try {
        results.push(kind === "events" ? await importEvent(rows[index], uid, identity, preview === true) : await importAttendance(rows[index], uid, identity, preview === true));
      } catch (error) {
        if (error instanceof HttpsError) throw new HttpsError(error.code, `Spreadsheet row ${rowNumbers?.[index] ?? rowOffset + index + 2}: ${error.message}`);
        throw error;
      }
    }
    return {success: true, results};
  });
});
