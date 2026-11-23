import {
  assertMaintenanceAvailable, withMaintenanceWrite,
} from "./maintenance_access";
import "./global_options";
import {ensureEventCounters, flushEventCounters,
  replaceCounterBaseline, writeCounterDelta} from "./attendance_counters";
import {isReconciliationOutput} from "./attendance_reconciliation_policy";
/* eslint-disable valid-jsdoc, require-jsdoc */
import {
  FieldPath,
  DocumentData,
  FieldValue,
  Timestamp,
  getFirestore,
} from "firebase-admin/firestore";
import {getApps, initializeApp} from "firebase-admin/app";
import {randomUUID} from "node:crypto";
import {onDocumentCreated, onDocumentWritten}
  from "firebase-functions/v2/firestore";
import {HttpsError, onCall} from "firebase-functions/v2/https";
if (getApps().length === 0) {
  initializeApp();
}
const db = getFirestore();
const region = "asia-southeast1";
const statuses = [
  "absent",
  "present",
  "inOnly",
  "outOnly",
  "excused",
] as const;
type AttendanceStatus = typeof statuses[number];
interface AttendanceActionData {
  eventId?: unknown;
  action?: unknown;
  requestId?: unknown;
}
interface AttendanceUpdateData {
  eventId?: unknown;
  studentId?: unknown;
  attendanceStatus?: unknown;
}
interface EventData {
  eventId?: unknown;
  noSignOut?: unknown;
}
interface ExcuseReviewData {
  excuseLetterId?: unknown;
  decision?: unknown;
}
/** Returns a required trimmed string. */
function requiredString(value: unknown, name: string): string {
  if (typeof value !== "string" || value.trim().length === 0) {
    throw new HttpsError("invalid-argument", `${name} is required.`);
  }
  return value.trim();
}
/** Returns true when a value is a supported attendance status. */
function isStatus(value: unknown): value is AttendanceStatus {
  return typeof value === "string" &&
    statuses.includes(value as AttendanceStatus);
}
/** Converts a stored numeric value into a safe non-negative number. */
function safeNumber(value: unknown): number {
  if (typeof value !== "number" || !Number.isFinite(value)) {
    return 0;
  }
  return Math.max(0, value);
}
/** Verifies an active administrator account. */
async function verifyAdministrator(uid: string): Promise<void> {
  const snapshot = await db.collection("users").doc(uid).get();
  const data = snapshot.data();
  const role = data?.role;
  if (
    !snapshot.exists ||
    data?.isActive !== true ||
    (role !== "admin" && role !== "superAdmin")
  ) {
    throw new HttpsError(
      "permission-denied",
      "Only an active administrator may perform this action."
    );
  }
}
/** Resolves and verifies the active student owned by an auth UID. */
async function studentIdentity(
  uid: string
): Promise<{uid: string; studentId: string}> {
  const [userSnapshot, studentSnapshot] = await Promise.all([
    db.collection("users").doc(uid).get(),
    db.collection("students").doc(uid).get(),
  ]);
  const user = userSnapshot.data();
  const student = studentSnapshot.data();
  if (
    !userSnapshot.exists ||
    user?.role !== "student" ||
    user?.isActive !== true ||
    !studentSnapshot.exists
  ) {
    throw new HttpsError(
      "permission-denied",
      "Only an active student may record attendance."
    );
  }
  const studentId = String(
    student?.studentId ?? user?.accountId ?? ""
  ).trim().toUpperCase();
  if (studentId.length === 0) {
    throw new HttpsError(
      "failed-precondition",
      "Your account has no Student ID."
    );
  }
  const mapping = await db.collection("student_ids").doc(studentId).get();
  if (!mapping.exists || mapping.data()?.uid !== uid) {
    throw new HttpsError(
      "permission-denied",
      "Your Student ID mapping is invalid."
    );
  }
  return {uid, studentId};
}
/** Resolves a Student ID to a registered UID. */
async function studentUidForId(studentId: string): Promise<string> {
  const normalized = studentId.trim().toUpperCase();
  const mapping = await db.collection("student_ids").doc(normalized).get();
  const uid = String(mapping.data()?.studentRecordId ??
    mapping.data()?.uid ?? "").trim();
  if (uid.length === 0) {
    throw new HttpsError("not-found", "The student account was not found.");
  }
  return uid;
}
/** Calculates attendance from a manual override or recorded timestamps. */
function calculatedStatus(
  attendance: DocumentData
): AttendanceStatus {
  if (isStatus(attendance.manualStatus)) {
    return attendance.manualStatus;
  }
  const hasTimeIn = attendance.timeIn instanceof Timestamp;
  const hasTimeOut = attendance.timeOut instanceof Timestamp;
  if (hasTimeIn && hasTimeOut) {
    return "present";
  }
  if (hasTimeIn) {
    return "inOnly";
  }
  if (hasTimeOut) {
    return "outOnly";
  }
  return "absent";
}
/** Calculates service points for one final attendance status. */
function pointsForStatus(
  status: AttendanceStatus,
  pointsPerSignature: number,
  noSignOut: boolean
): number {
  if (status === "excused") {
    return Math.round(
      noSignOut ? pointsPerSignature / 2 : pointsPerSignature
    );
  }
  if (status === "present") {
    return 0;
  }
  if (noSignOut && status === "inOnly") {
    return 0;
  }
  if (status === "inOnly" || status === "outOnly") {
    return pointsPerSignature;
  }
  if (noSignOut && status === "absent") {
    return pointsPerSignature;
  }
  return pointsPerSignature * 2;
}
/**
 * Reconciles one attendance document with student and event totals.
 * Applied fields make this transaction safe to run repeatedly.
 */
export async function reconcileAttendance(
  eventId: string,
  studentId: string
): Promise<void> {
  const normalizedId = studentId.trim().toUpperCase();
  const eventRef = db.collection("events").doc(eventId);
  const attendanceRef = eventRef.collection("attendance").doc(normalizedId);
  const current = await attendanceRef.get();
  if (!current.exists) return;
  const uid = String(current.get("studentRecordId") ?? "").trim() ||
    await studentUidForId(normalizedId);
  await ensureEventCounters(eventId);
  const studentRef = db.collection("students").doc(uid);
  await db.runTransaction(async (transaction) => {
    const [eventSnapshot, studentSnapshot, attendanceSnapshot] =
      await Promise.all([
        transaction.get(eventRef),
        transaction.get(studentRef),
        transaction.get(attendanceRef),
      ]);
    if (!eventSnapshot.exists || !studentSnapshot.exists ||
      eventSnapshot.get("status") === "deleting" ||
      studentSnapshot.get("accountStatus") === "deleting") {
      return;
    }
    if (!attendanceSnapshot.exists) {
      return;
    }
    const event = eventSnapshot.data() ?? {};
    const student = studentSnapshot.data() ?? {};
    const attendance = attendanceSnapshot.data() ?? {};
    const eventPoints = event.pointsPerSignature;
    if (
      typeof eventPoints !== "number" ||
      !Number.isInteger(eventPoints) ||
      eventPoints <= 0
    ) {
      throw new Error("The event has invalid points per signature.");
    }
    const nextStatus = calculatedStatus(attendance);
    const pointsFinalized = event.status === "closed";
    const noSignOut = event.noSignOut === true;
    const nextPoints = pointsFinalized ?
      pointsForStatus(nextStatus, eventPoints, noSignOut) : 0;
    const oldStatus = isStatus(attendance.appliedStatus) ?
      attendance.appliedStatus : null;
    const oldPoints = safeNumber(attendance.appliedServicePoints);
    const alreadyCorrect =
      attendance.studentTotalsApplied === true &&
      oldStatus === nextStatus &&
      oldPoints === nextPoints &&
      attendance.attendanceStatus === nextStatus &&
      attendance.servicePoints === nextPoints &&
      attendance.pointsFinalized === pointsFinalized;
    if (alreadyCorrect) {
      return;
    }
    const studentUpdates: Record<string, unknown> = {
      updatedAt: FieldValue.serverTimestamp(),
    };
    const eventDeltas: Record<string, number> = {};
    if (oldStatus !== null && oldStatus !== nextStatus) {
      studentUpdates[oldStatus] = Math.max(
        0,
        safeNumber(student[oldStatus]) - 1
      );
      eventDeltas[oldStatus] = -1;
    }
    if (oldStatus !== nextStatus) {
      studentUpdates[nextStatus] = safeNumber(student[nextStatus]) + 1;
      eventDeltas[nextStatus] = 1;
      if (oldStatus === null) eventDeltas.attendanceCount = 1;
    }
    const difference = nextPoints - oldPoints;
    if (difference !== 0) {
      studentUpdates.servicingPoints = Math.max(
        0,
        safeNumber(student.servicingPoints) + difference
      );
      eventDeltas.totalServicePoints = difference;
    }
    transaction.update(studentRef, studentUpdates);
    writeCounterDelta(transaction, eventId, normalizedId, eventDeltas);
    transaction.set(attendanceRef, {
      eventId,
      studentId: normalizedId,
      uid: student.uid ?? null,
      studentRecordId: uid,
      attendanceStatus: nextStatus,
      servicePoints: nextPoints,
      appliedStatus: nextStatus,
      appliedServicePoints: nextPoints,
      studentTotalsApplied: true,
      pointsFinalized,
      pointsFinalizedAt: pointsFinalized ?
        attendance.pointsFinalizedAt ?? FieldValue.serverTimestamp() : null,
      updatedAt: FieldValue.serverTimestamp(),
    }, {merge: true});
  });
}
/** Records an authenticated student's online sign-in or sign-out. */
export const recordStudentAttendance = onCall(
  {region, timeoutSeconds: 120, memory: "256MiB"},
  async (request) => {
    await assertMaintenanceAvailable();
    if (!request.auth) {
      throw new HttpsError("unauthenticated", "You must be logged in.");
    }
    const input = request.data as AttendanceActionData;
    const eventId = requiredString(input?.eventId, "Event ID");
    const action = requiredString(input?.action, "Attendance action");
    if (action !== "signIn" && action !== "signOut") {
      throw new HttpsError("invalid-argument", "Invalid attendance action.");
    }
    const requestId = typeof input?.requestId === "string" ?
      input.requestId.trim() : "";
    if (requestId && !/^[a-zA-Z0-9_-]{16,100}$/.test(requestId)) {
      throw new HttpsError("invalid-argument", "Invalid request ID.");
    }
    const identity = await studentIdentity(request.auth.uid);
    await ensureEventCounters(eventId);
    const eventRef = db.collection("events").doc(eventId);
    const attendanceRef = eventRef
      .collection("attendance").doc(identity.studentId);
    const result = await db.runTransaction(async (transaction) => {
      const [eventSnapshot, attendanceSnapshot] = await Promise.all([
        transaction.get(eventRef),
        transaction.get(attendanceRef),
      ]);
      if (!eventSnapshot.exists) {
        throw new HttpsError("not-found", "The event was not found.");
      }
      const event = eventSnapshot.data() ?? {};
      const attendance = attendanceSnapshot.data() ?? {};
      const requestField = action === "signIn" ?
        "signInRequestId" : "signOutRequestId";
      const signature = action === "signIn" ?
        attendance.timeIn : attendance.timeOut;
      if (requestId && attendance.uid === identity.uid &&
          attendance[requestField] === requestId &&
          signature instanceof Timestamp) {
        return String(attendance.attendanceStatus ?? "inOnly");
      }
      if (action === "signIn" && attendance.timeIn instanceof Timestamp) {
        throw new HttpsError(
          "already-exists",
          "You already have a sign-in record for this event.",
          {reason: "duplicate-sign-in"}
        );
      }

      if (action === "signOut" && attendance.timeOut instanceof Timestamp) {
        throw new HttpsError(
          "already-exists",
          "You already have a sign-out record for this event.",
          {reason: "duplicate-sign-out"}
        );
      }
      const requiredPhase = action === "signIn" ?
        "signInOpen" : "signOutOpen";
      if (
        event.status !== "ongoing" ||
        event.attendancePhase !== requiredPhase
      ) {
        throw new HttpsError(
          "failed-precondition",
          action === "signIn" ?
            "Student sign-in is not open." :
            "Student sign-out is not open."
        );
      }
      const data: Record<string, unknown> = {
        eventId,
        uid: identity.uid,
        studentId: identity.studentId,
        manualStatus: FieldValue.delete(),
        faceVerified: true,
        faceVerifiedAt: FieldValue.serverTimestamp(),
        attendanceSource: "online",
        updatedAt: FieldValue.serverTimestamp(),
      };
      if (requestId) data[requestField] = requestId;
      if (action === "signIn") {
        data.timeIn = FieldValue.serverTimestamp();
      } else {
        data.timeOut = FieldValue.serverTimestamp();
      }
      if (!attendanceSnapshot.exists) {
        data.timeIn = action === "signIn" ?
          FieldValue.serverTimestamp() : null;
        data.timeOut = action === "signOut" ?
          FieldValue.serverTimestamp() : null;
        data.appliedStatus = null;
        data.appliedServicePoints = 0;
        data.studentTotalsApplied = false;
        data.createdAt = FieldValue.serverTimestamp();
      }
      const hadOtherSignature = action === "signIn" ?
        attendance.timeOut instanceof Timestamp :
        attendance.timeIn instanceof Timestamp;
      const nextStatus = hadOtherSignature ? "present" :
        action === "signIn" ? "inOnly" : "outOnly";
      data.attendanceStatus = nextStatus;
      transaction.set(attendanceRef, data, {merge: true});
      return nextStatus;
    });
    // The durable Firestore trigger owns totals; do not turn a saved
    // signature into an error if background reconciliation is delayed.
    return {
      success: true,
      eventId,
      studentId: identity.studentId,
      attendanceStatus: result,
      message: result === "present" ?
        "Attendance recorded. Your status is Present." :
        result === "inOnly" ?
          "Sign-in recorded. Your status is In Only." :
          "Sign-out recorded. Your status is Out Only.",
    };
  }
);
/** Keeps totals synchronized after any attendance write. */
export const syncAttendanceTotals = onDocumentWritten(
  {
    region,
    document: "events/{eventId}/attendance/{studentId}",
    timeoutSeconds: 120,
    memory: "256MiB",
    retry: true,
  },
  async (event) => {
    if (!event.data?.after.exists) {
      return;
    }
    const before = event.data.before.data();
    const after = event.data.after.data();
    if (isReconciliationOutput(before, after, calculatedStatus(after ?? {}))) {
      return;
    }
    await reconcileAttendance(event.params.eventId, event.params.studentId);
  }
);
/** Allows an administrator to override attendance while preserving times. */
export const updateAttendanceStatus = onCall(
  {region, timeoutSeconds: 60, memory: "256MiB"},
  async (request) => {
    await assertMaintenanceAvailable();
    if (!request.auth) {
      throw new HttpsError("unauthenticated", "You must be logged in.");
    }
    await verifyAdministrator(request.auth.uid);
    const input = request.data as AttendanceUpdateData;
    const eventId = requiredString(input?.eventId, "Event ID");
    const studentId = requiredString(
      input?.studentId,
      "Student ID"
    ).toUpperCase();
    if (!isStatus(input?.attendanceStatus)) {
      throw new HttpsError("invalid-argument", "Invalid attendance status.");
    }
    const uid = await studentUidForId(studentId);
    const eventRef = db.collection("events").doc(eventId);
    const attendanceRef = eventRef.collection("attendance").doc(studentId);
    const [eventSnapshot, attendanceSnapshot] = await Promise.all([
      eventRef.get(),
      attendanceRef.get(),
    ]);
    if (!eventSnapshot.exists) {
      throw new HttpsError("not-found", "The event was not found.");
    }
    await attendanceRef.set({
      eventId,
      uid,
      studentId,
      manualStatus: input.attendanceStatus,
      manualStatusUpdatedBy: request.auth.uid,
      manualStatusUpdatedAt: FieldValue.serverTimestamp(),
      createdAt: attendanceSnapshot.exists ?
        attendanceSnapshot.data()?.createdAt ??
          FieldValue.serverTimestamp() :
        FieldValue.serverTimestamp(),
      appliedStatus: attendanceSnapshot.exists ?
        attendanceSnapshot.data()?.appliedStatus ?? null : null,
      appliedServicePoints: attendanceSnapshot.exists ?
        safeNumber(attendanceSnapshot.data()?.appliedServicePoints) : 0,
      studentTotalsApplied: attendanceSnapshot.exists ?
        attendanceSnapshot.data()?.studentTotalsApplied === true : false,
      updatedAt: FieldValue.serverTimestamp(),
    }, {merge: true});
    await reconcileAttendance(eventId, studentId);
    return {success: true, eventId, studentId};
  }
);
/** Rebuilds event counters from reconciled attendance records. */
export const rebuildEventAttendanceCounts = onCall(
  {region, timeoutSeconds: 540, memory: "512MiB"},
  async (request) => {
    await assertMaintenanceAvailable();
    if (!request.auth) {
      throw new HttpsError("unauthenticated", "You must be logged in.");
    }
    await verifyAdministrator(request.auth.uid);
    const input = request.data as EventData;
    const eventId = requiredString(input?.eventId, "Event ID");
    const eventRef = db.collection("events").doc(eventId);
    const snapshot = await eventRef.collection("attendance").get();
    const totals: Record<AttendanceStatus, number> = {
      absent: 0,
      present: 0,
      inOnly: 0,
      outOnly: 0,
      excused: 0,
    };
    let totalServicePoints = 0;
    for (const document of snapshot.docs) {
      const data = document.data();
      if (isStatus(data.attendanceStatus)) {
        totals[data.attendanceStatus]++;
      }
      totalServicePoints += safeNumber(data.servicePoints);
    }
    await replaceCounterBaseline(eventRef, {
      ...totals, totalServicePoints, attendanceCount: snapshot.size,
    });
    return {success: true, eventId, ...totals, totalServicePoints};
  }
);
/** Rebuilds every student and event total from attendance documents. */
export const rebuildAllAttendanceTotals = onCall(
  {region, timeoutSeconds: 540, memory: "1GiB"},
  async (request) => {
    await assertMaintenanceAvailable();
    if (!request.auth) {
      throw new HttpsError("unauthenticated", "You must be logged in.");
    }
    await verifyAdministrator(request.auth.uid);
    const students = await db.collection("students").get();
    const studentTotals = new Map<string, Record<string, number>>();
    const studentIds = new Map<string, string>();
    for (const student of students.docs) {
      studentTotals.set(student.id, {
        absent: 0,
        present: 0,
        inOnly: 0,
        outOnly: 0,
        excused: 0,
        servicingPoints: 0,
      });
      const id = String(student.data().studentId ?? "")
        .trim().toUpperCase();
      if (id.length > 0) {
        studentIds.set(id, student.id);
      }
    }
    const events = await db.collection("events").get();
    let repairedRecords = 0;
    for (const event of events.docs) {
      const data = event.data();
      const points = safeNumber(data.pointsPerSignature);
      if (points <= 0) {
        continue;
      }
      const eventTotals: Record<string, number> = {
        absent: 0,
        present: 0,
        inOnly: 0,
        outOnly: 0,
        excused: 0,
        totalServicePoints: 0,
      };
      const attendance = await event.ref.collection("attendance").get();
      for (let start = 0; start < attendance.docs.length; start += 400) {
        const batch = db.batch();
        for (const document of attendance.docs.slice(start, start + 400)) {
          const record = document.data();
          const status = calculatedStatus(record);
          const pointsFinalized = data.status === "closed";
          const servicePoints = pointsFinalized ?
            pointsForStatus(status, points, data.noSignOut === true) : 0;
          const studentId = String(
            record.studentId ?? document.id
          ).trim().toUpperCase();
          const uid = String(record.uid ?? "").trim() ||
            studentIds.get(studentId) || "";
          eventTotals[status]++;
          eventTotals.totalServicePoints += servicePoints;
          const totals = studentTotals.get(uid);
          if (totals) {
            totals[status]++;
            totals.servicingPoints += servicePoints;
          }
          batch.set(document.ref, {
            eventId: event.id,
            studentId,
            uid,
            attendanceStatus: status,
            servicePoints,
            appliedStatus: status,
            appliedServicePoints: servicePoints,
            studentTotalsApplied: true,
            pointsFinalized,
            pointsFinalizedAt: pointsFinalized ?
              record.pointsFinalizedAt ?? FieldValue.serverTimestamp() : null,
            updatedAt: FieldValue.serverTimestamp(),
          }, {merge: true});
          repairedRecords++;
        }
        await batch.commit();
      }
      await replaceCounterBaseline(event.ref, {
        ...eventTotals, attendanceCount: attendance.size,
      });
    }
    const studentEntries = [...studentTotals.entries()];
    for (let start = 0; start < studentEntries.length; start += 400) {
      const batch = db.batch();
      for (const [uid, totals] of studentEntries.slice(start, start + 400)) {
        batch.set(db.collection("students").doc(uid), {
          ...totals,
          attendanceTotalsRebuiltAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        }, {merge: true});
      }
      await batch.commit();
    }
    return {
      success: true,
      eventsProcessed: events.size,
      studentsProcessed: students.size,
      attendanceRecordsProcessed: repairedRecords,
    };
  }
);
export const closeEvent = onCall(
  {region, timeoutSeconds: 540, memory: "512MiB"},
  async (request) => {
    await assertMaintenanceAvailable();
    if (!request.auth) {
      throw new HttpsError("unauthenticated", "You must be logged in.");
    }
    await verifyAdministrator(request.auth.uid);
    const input = request.data as EventData;
    const eventId = requiredString(input?.eventId, "Event ID");
    const requestedNoSignOut = input?.noSignOut === true;
    const eventRef = db.collection("events").doc(eventId);
    const eventSnapshot = await eventRef.get();
    if (!eventSnapshot.exists) {
      throw new HttpsError("not-found", "The event was not found.");
    }
    const event = eventSnapshot.data() ?? {};
    if (
      event.status === "closed" &&
      event.attendanceFinalized === true
    ) {
      return {success: true, alreadyClosed: true, eventId};
    }
    const resumingClosedFinalization =
      event.status === "closed" && event.attendanceFinalized !== true;
    const continuingOpenFinalization =
      event.status === "ongoing" && event.attendancePhase === "finalizing";
    const noSignOut =
      resumingClosedFinalization || continuingOpenFinalization ?
        event.noSignOut === true : requestedNoSignOut;
    if (
      !resumingClosedFinalization &&
      (
        event.status !== "ongoing" ||
        (
          noSignOut ?
            !["signInClosed", "finalizing"].includes(
              event.attendancePhase
            ) :
            !["signOutOpen", "finalizing"].includes(event.attendancePhase)
        )
      )
    ) {
      throw new HttpsError(
        "failed-precondition",
        noSignOut ?
          "Sign-in must be closed before closing without sign-out." :
          "Sign-out must be open before closing the event."
      );
    }
    await db.runTransaction(async (tx) => {
      const jobRef = db.collection("attendanceClosingJobs").doc(eventId);
      const [latest, job] = await Promise.all([
        tx.get(eventRef), tx.get(jobRef),
      ]);
      if (!latest.exists || latest.get("status") === "deleting") {
        throw new HttpsError("failed-precondition", "Event unavailable.");
      }
      if (latest.get("attendanceFinalized") === true) return;
      if (job.exists) return;
      const latestStatus = latest.get("status");
      const phase = latest.get("attendancePhase");
      const resumable = latestStatus === "closed" &&
        latest.get("attendanceFinalized") !== true;
      const allowed = noSignOut ? ["signInClosed", "finalizing"] :
        ["signOutOpen", "finalizing"];
      if (!resumable && (latestStatus !== "ongoing" ||
          !allowed.includes(phase))) {
        throw new HttpsError("failed-precondition",
          "The attendance phase changed. Refresh and try again.");
      }
      tx.update(eventRef, {
        attendancePhase: "finalizing", noSignOut,
        attendanceFinalized: false,
        eventClosedAt: latest.get("eventClosedAt") ??
          FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
      tx.create(jobRef, {
        state: "pending", stage: "roster", cursor: "", processed: 0,
        eventId, noSignOut, createdAt: FieldValue.serverTimestamp(),
      });
    });
    return {
      success: true, processing: true, eventId,
      message: "Event is closing. Attendance will be finalized " +
        "automatically; you may leave this page.",
    };
  }
);
/** Reviews an excuse letter and routes acceptance through reconciliation. */
/** Resumes a bounded closing job with an exclusive expiring lease. */
export async function resumeEventClosure(eventId: string): Promise<void> {
  const jobRef = db.collection("attendanceClosingJobs").doc(eventId);
  const eventRef = db.collection("events").doc(eventId);
  const owner = randomUUID();
  const deadline = Date.now() + 180000;
  const acquired = await db.runTransaction(async (tx) => {
    const job = await tx.get(jobRef);
    if (!job.exists || job.get("state") !== "pending") return false;
    const lease = job.get("leaseUntil");
    if (lease instanceof Timestamp && lease.toMillis() > Date.now()) {
      return false;
    }
    tx.update(jobRef, {
      owner, leaseUntil: Timestamp.fromMillis(Date.now() + 240000),
    });
    return true;
  });
  if (!acquired) return;
  try {
    while (Date.now() < deadline) {
      const job = await jobRef.get();
      if (job.get("owner") !== owner) return;
      const cursor = String(job.get("cursor") ?? "");
      const stage = job.get("stage");
      if (stage === "roster") {
        let query = db.collection("users").orderBy(FieldPath.documentId());
        if (cursor) query = query.startAfter(cursor);
        const page = await query.limit(50).get();
        const active = page.docs.filter((doc) =>
          doc.get("role") === "student" && doc.get("isActive") === true
        );
        const profiles = active.length ? await db.getAll(
          ...active.map((doc) => db.collection("students").doc(doc.id))
        ) : [];
        const roster = profiles.flatMap((doc, i) => {
          const studentId = String(doc.get("studentId") ??
            active[i].get("accountId") ?? "").trim().toUpperCase();
          return doc.exists && studentId ? [{uid: doc.id, studentId}] : [];
        });
        await db.runTransaction(async (tx) => {
          const [latest, event] = await Promise.all([
            tx.get(jobRef), tx.get(eventRef),
          ]);
          if (latest.get("owner") !== owner) {
            throw new Error("Closing lease lost.");
          }
          if (!event.exists || event.get("status") === "deleting") {
            tx.update(jobRef, {state: "cancelled", leaseUntil: null});
            return;
          }
          const refs = roster.map((record) =>
            eventRef.collection("attendance").doc(record.studentId)
          );
          const existing = await Promise.all(refs.map((ref) => tx.get(ref)));
          roster.forEach((record, i) => {
            const data: DocumentData = {
              eventId, uid: record.uid, studentId: record.studentId,
              finalized: true, finalizedAt: FieldValue.serverTimestamp(),
              updatedAt: FieldValue.serverTimestamp(),
            };
            if (!existing[i].exists) {
              Object.assign(data, {
                timeIn: null, timeOut: null, attendanceStatus: "absent",
                servicePoints: 0, appliedStatus: null,
                appliedServicePoints: 0, studentTotalsApplied: false,
                createdAt: FieldValue.serverTimestamp(),
              });
            }
            tx.set(refs[i], data, {merge: true});
          });
          const processed = Number(latest.get("processed") ?? 0) +
            roster.length;
          tx.update(jobRef, {
            processed, cursor: page.docs[page.size - 1]?.id ?? "",
            ...(page.size < 50 ? {stage: "reconcile", cursor: ""} : {}),
          });
          if (page.size < 50) {
            tx.update(eventRef, {
              status: "closed", attendancePhase: "closed",
              attendanceRosterSize: processed,
              updatedAt: FieldValue.serverTimestamp(),
            });
          }
        });
      } else if (stage === "reconcile") {
        let query = eventRef.collection("attendance")
          .orderBy(FieldPath.documentId());
        if (cursor) query = query.startAfter(cursor);
        const page = await query.limit(25).get();
        // Five concurrent reconciliations limit shard contention.
        for (let start = 0; start < page.size; start += 5) {
          await Promise.all(page.docs.slice(start, start + 5).map((doc) =>
            reconcileAttendance(eventId, doc.id)
          ));
        }
        await db.runTransaction(async (tx) => {
          const latest = await tx.get(jobRef);
          if (latest.get("owner") !== owner) {
            throw new Error("Closing lease lost.");
          }
          tx.update(jobRef, {
            cursor: page.docs[page.size - 1]?.id ?? "",
            ...(page.size < 25 ? {stage: "finish", cursor: ""} : {}),
          });
        });
      } else if (stage === "finish") {
        await flushEventCounters(eventId);
        await db.runTransaction(async (tx) => {
          const [latest, currentEvent] = await Promise.all([
            tx.get(jobRef), tx.get(eventRef),
          ]);
          if (latest.get("owner") !== owner) {
            throw new Error("Closing lease lost.");
          }
          if (!currentEvent.exists ||
              currentEvent.get("status") === "deleting") {
            tx.update(jobRef, {state: "cancelled", leaseUntil: null});
            return;
          }
          tx.update(eventRef, {
            attendanceFinalized: true,
            attendanceFinalizedAt: FieldValue.serverTimestamp(),
          });
          tx.update(jobRef, {
            state: "completed", leaseUntil: null,
            completedAt: FieldValue.serverTimestamp(),
          });
        });
        return;
      } else {
        throw new Error("Unknown closing stage.");
      }
      if ((await jobRef.get()).get("state") !== "pending") return;
    }
  } finally {
    await db.runTransaction(async (tx) => {
      const job = await tx.get(jobRef);
      if (job.exists && job.get("owner") === owner) {
        tx.update(jobRef, {leaseUntil: null});
      }
    });
  }
}

/** Existing scheduler recovers interrupted or time-bounded closing jobs. */
export async function resumePendingEventClosures(): Promise<void> {
  const jobs = await db.collection("attendanceClosingJobs")
    .where("state", "==", "pending").limit(5).get();
  // One job per scheduler run keeps the scheduler within its timeout.
  for (const job of jobs.docs) {
    const lease = job.get("leaseUntil");
    if (!(lease instanceof Timestamp) || lease.toMillis() <= Date.now()) {
      await resumeEventClosure(job.id);
      break;
    }
  }
}

export const finalizeEventAttendance = onDocumentCreated({
  region, document: "attendanceClosingJobs/{eventId}",
  timeoutSeconds: 300, memory: "256MiB", cpu: "gcf_gen1",
  maxInstances: 2, retry: true,
}, async (event) => {
  await resumeEventClosure(event.params.eventId);
});

export const reviewExcuseLetter = onCall(
  {region, timeoutSeconds: 120, memory: "256MiB"},
  async (request) => {
    return withMaintenanceWrite(request.auth?.uid, async () => {
      await assertMaintenanceAvailable();
      if (!request.auth) {
        throw new HttpsError("unauthenticated", "You must be logged in.");
      }
      await verifyAdministrator(request.auth.uid);
      const input = request.data as ExcuseReviewData;
      const letterId = requiredString(
        input?.excuseLetterId,
        "Excuse letter ID"
      );
      const decision = requiredString(input?.decision, "Decision");
      if (decision !== "accepted" && decision !== "rejected") {
        throw new HttpsError("invalid-argument", "Invalid review decision.");
      }
      const letterRef = db.collection("excuseLetters").doc(letterId);
      const letterSnapshot = await letterRef.get();
      if (!letterSnapshot.exists) {
        throw new HttpsError("not-found", "The excuse letter was not found.");
      }
      const letter = letterSnapshot.data() ?? {};
      if (letter.status !== "pending") {
        throw new HttpsError(
          "failed-precondition",
          "This excuse letter has already been reviewed."
        );
      }
      const studentId = requiredString(
        letter.studentId,
        "Student ID"
      ).toUpperCase();
      const uid = String(
        letter.uid ?? letter.studentUid ?? letter.userId ?? ""
      ).trim() ||
      await studentUidForId(studentId);
      const eventIdText = String(letter.eventId ?? "").trim();
      if (decision === "rejected") {
        await letterRef.update({
          status: "rejected",
          reviewedBy: request.auth.uid,
          reviewedAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        });
        return {success: true, decision};
      }
      const eventId = requiredString(eventIdText, "Event ID");
      const attendanceRef = db.collection("events").doc(eventId)
        .collection("attendance").doc(studentId);
      const previousAttendance = await attendanceRef.get();
      const previousPoints = safeNumber(
        previousAttendance.data()?.appliedServicePoints ??
      previousAttendance.data()?.servicePoints
      );
      await attendanceRef.set({
        eventId,
        uid,
        studentId,
        manualStatus: "excused",
        excuseLetterId: letterId,
        excuseApprovedBy: request.auth.uid,
        excuseApprovedAt: FieldValue.serverTimestamp(),
        createdAt: previousAttendance.exists ?
          previousAttendance.data()?.createdAt ??
          FieldValue.serverTimestamp() :
          FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
      await reconcileAttendance(eventId, studentId);
      const finalAttendance = await attendanceRef.get();
      const removedPoints = previousPoints -
      safeNumber(finalAttendance.data()?.servicePoints);
      await letterRef.update({
        status: "accepted",
        attendancePath: attendanceRef.path,
        reviewedBy: request.auth.uid,
        reviewedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
      return {
        success: true,
        decision,
        attendancePath: attendanceRef.path,
        removedServicePoints: Math.max(0, removedPoints),
      };
    });
  }
);
