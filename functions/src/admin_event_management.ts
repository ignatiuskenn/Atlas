import {assertMaintenanceAvailable} from "./maintenance_access";
import "./global_options";
import {getApp} from "firebase-admin/app";
import {FieldValue, getFirestore, Timestamp} from "firebase-admin/firestore";
import {HttpsError, onCall} from "firebase-functions/v2/https";
const region = "asia-southeast1";
/**
 * Validates one Firestore document identifier.
 * @param {unknown} value Untrusted identifier.
 * @return {string} Validated identifier.
 */
function documentId(value: unknown): string {
  if (typeof value !== "string" || value.length === 0 ||
    value !== value.trim() || value.includes("/") ||
    value === "." || value === ".." || value.length > 500) {
    throw new HttpsError("invalid-argument", "Invalid document identifier.");
  }
  return value;
}
/**
 * Authorizes a current administrator using the authoritative profile.
 * @param {string} uid Caller UID.
 * @return {Promise<void>} Resolves when authorized.
 */
async function verifyAdmin(uid: string): Promise<void> {
  const user = await getFirestore().collection("users").doc(uid).get();
  if (!user.exists || user.get("isActive") !== true ||
    !["admin", "superAdmin"].includes(user.get("role"))) {
    throw new HttpsError("permission-denied", "Active admin access required.");
  }
}
/**
 * Formats a stored value for the Actions column.
 * @param {unknown} value Stored value.
 * @return {string} Human-readable value.
 */
function readable(value: unknown): string {
  if (value instanceof Timestamp) {
    return new Intl.DateTimeFormat("en-US", {
      timeZone: "Asia/Manila",
      year: "numeric", month: "long", day: "numeric",
      hour: "numeric", minute: "2-digit", hour12: true,
    }).format(value.toDate());
  }
  return value === null || value === undefined ? "Not recorded" : String(value);
}
/**
 * Canonicalizes attendance statuses without treating unknown values as absent.
 * @param {unknown} value Stored status.
 * @return {string} Canonical status or the original value.
 */
function statusKey(value: unknown): string {
  const text = String(value ?? "").trim();
  switch (text.toLowerCase().replace(/[\s_-]/g, "")) {
  case "present": case "complete": case "completed": return "present";
  case "absent": return "absent";
  case "excused": case "excuse": return "excused";
  case "inonly": case "presentin": case "signinonly": return "inOnly";
  case "outonly": case "presentout": case "signoutonly": return "outOnly";
  default: return text;
  }
}
/**
 * Formats an attendance status.
 * @param {unknown} value Stored status.
 * @return {string} Display label.
 */
function statusLabel(value: unknown): string {
  const key = statusKey(value);
  const labels: Record<string, string> = {
    present: "Present", absent: "Absent", excused: "Excused",
    inOnly: "In Only", outOnly: "Out Only",
  };
  return labels[key] ?? (key || "Not recorded");
}
/**
 * Validates a required profile text field.
 * @param {unknown} value Submitted value.
 * @param {string} label Field label.
 * @return {string} Validated text.
 */
function requiredText(value: unknown, label: string): string {
  if (typeof value !== "string" || !value.trim()) {
    throw new HttpsError("invalid-argument", `${label} is required.`);
  }
  return value.trim();
}
/** Updates event details and creates its descriptive audit entry atomically. */
export const updateEventDetails = onCall(
  {region, timeoutSeconds: 60, memory: "256MiB"},
  async (request) => {
    await assertMaintenanceAvailable();
    if (!request.auth) {
      throw new HttpsError("unauthenticated", "You must be logged in.");
    }
    const uid = request.auth.uid;
    await verifyAdmin(uid);
    const input = request.data ?? {};
    const eventId = documentId(input.eventId);
    const radius = Number(input.radiusMeters);
    const points = Number(input.pointsPerSignature);
    const dateMillis = Number(input.dateMillis);
    const startMillis = Number(input.startTimeMillis);
    const latitude = Number(input.latitude);
    const longitude = Number(input.longitude);
    if (!Number.isFinite(radius) || radius < 1 || radius > 5000 ||
      !Number.isInteger(points) || points < 1 ||
      !Number.isFinite(dateMillis) || !Number.isFinite(startMillis) ||
      !Number.isFinite(new Date(dateMillis).getTime()) ||
      !Number.isFinite(new Date(startMillis).getTime()) ||
      !Number.isFinite(latitude) || latitude < -90 || latitude > 90 ||
      !Number.isFinite(longitude) || longitude < -180 || longitude > 180) {
      throw new HttpsError("invalid-argument", "Invalid event field values.");
    }
    const updates: Record<string, unknown> = {
      eventName: requiredText(input.eventName, "Event name"),
      locationName: requiredText(input.locationName, "Location"),
      description: typeof input.description === "string" ?
        input.description.trim() || "N/A" : "N/A",
      radiusMeters: radius,
      pointsPerSignature: points,
      date: Timestamp.fromMillis(dateMillis),
      startTime: Timestamp.fromMillis(startMillis),
      latitude,
      longitude,
    };
    const labels: Record<string, string> = {
      eventName: "Event name", locationName: "Location",
      description: "Description", radiusMeters: "Radius (meters)",
      pointsPerSignature: "Points per signature", date: "Date",
      startTime: "Start time", latitude: "Latitude", longitude: "Longitude",
    };
    const db = getFirestore();
    const ref = db.collection("events").doc(eventId);
    const audit = db.collection("audit_logs").doc();
    await db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) {
        throw new HttpsError("not-found", "The event no longer exists.");
      }
      if (snapshot.get("status") === "deleting") {
        throw new HttpsError(
          "failed-precondition", "Event deletion is active.",
        );
      }
      const before = snapshot.data() ?? {};
      const changes: Record<string, unknown> = {};
      const descriptions: string[] = [];
      for (const [field, value] of Object.entries(updates)) {
        const old = before[field];
        const same = old instanceof Timestamp && value instanceof Timestamp ?
          old.isEqual(value) : old === value;
        if (!same) {
          changes[field] = {from: old ?? null, to: value};
          descriptions.push(
            `${labels[field]}: ${readable(old)} → ${readable(value)}`,
          );
        }
      }
      if (descriptions.length === 0) return;
      const title = String(before.eventName ?? before.name ?? eventId);
      const reconcileClosedPoints =
        changes.pointsPerSignature !== undefined &&
        before.status === "closed" && before.attendanceFinalized === true;
      transaction.update(ref, {
        ...updates, updatedBy: uid, updatedAt: FieldValue.serverTimestamp(),
        ...(reconcileClosedPoints ? {pointsReconciliationPending: true} : {}),
      });
      transaction.create(audit, {
        action: `Edited event titled “${title}”: ` +
          descriptions.join("; "),
        actionType: "eventEdited", eventId, eventName: updates.eventName,
        changes, performedBy: uid, status: "completed",
        createdAt: FieldValue.serverTimestamp(),
      });
    });
    return {success: true, eventId};
  },
);
/**
 * Audits the existing attendance callable without replacing its points logic.
 * A stable operation ID makes retries reuse the same audit entry.
 */
export const updateAttendanceStatusWithAudit = onCall(
  {region, timeoutSeconds: 180, memory: "256MiB"},
  async (request) => {
    await assertMaintenanceAvailable();
    if (!request.auth) {
      throw new HttpsError("unauthenticated", "You must be logged in.");
    }
    const uid = request.auth.uid;
    await verifyAdmin(uid);
    const data = request.data ?? {};
    const eventId = documentId(data.eventId);
    const recordId = documentId(data.attendanceDocumentId);
    const operationId = documentId(data.operationId);
    const studentId = requiredText(data.studentId, "Student ID");
    const newStatus = statusKey(data.attendanceStatus);
    if (!["present", "absent", "inOnly", "outOnly", "excused"]
      .includes(newStatus)) {
      throw new HttpsError("invalid-argument", "Invalid attendance status.");
    }
    const db = getFirestore();
    const eventRef = db.collection("events").doc(eventId);
    const recordRef = eventRef.collection("attendance").doc(recordId);
    const auditRef = db.collection("audit_logs").doc(operationId);
    await db.runTransaction(async (transaction) => {
      const existing = await transaction.get(auditRef);
      if (existing.exists) {
        if (existing.get("performedBy") !== uid ||
          existing.get("eventId") !== eventId ||
          existing.get("attendanceDocumentId") !== recordId ||
          existing.get("newStatus") !== newStatus) {
          throw new HttpsError(
            "already-exists", "Audit operation ID conflict.",
          );
        }
        return;
      }
      const event = await transaction.get(eventRef);
      const record = await transaction.get(recordRef);
      if (!event.exists || !record.exists) {
        throw new HttpsError(
          "not-found", "Event or attendance record missing.",
        );
      }
      if (event.get("status") === "deleting") {
        throw new HttpsError(
          "failed-precondition", "Event deletion is active.",
        );
      }
      let studentUid = String(record.get("studentUid") ??
        record.get("uid") ?? "");
      if (!studentUid) {
        const mapping = await transaction.get(
          db.collection("student_ids").doc(studentId.toUpperCase()),
        );
        studentUid = String(mapping.get("uid") ?? "");
      }
      const student = studentUid ? await transaction.get(
        db.collection("students").doc(studentUid),
      ) : null;
      const profile = student?.data() ?? {};
      const storedId = String(profile.studentId ??
        record.get("studentId") ?? recordId);
      if (storedId.toUpperCase() !== studentId.toUpperCase()) {
        throw new HttpsError(
          "failed-precondition", "Student identity mismatch.",
        );
      }
      const raw = record.data() ?? {};
      const name = [profile.firstName ?? raw.firstName ?? "",
        profile.middleName ?? raw.middleName ?? "",
        profile.lastName ?? raw.lastName ?? ""]
        .filter(Boolean).join(" ").trim() || studentId;
      const title = String(event.get("eventName") ?? eventId);
      const oldStatus = statusKey(record.get("attendanceStatus"));
      transaction.create(auditRef, {
        action: `Attendance update requested for ${name} (${studentId}) ` +
          `from ${statusLabel(oldStatus)} to ${statusLabel(newStatus)} ` +
          `for event “${title}”`,
        actionType: "attendanceStatusChanged", status: "processing",
        eventId, eventName: title, attendanceDocumentId: recordId,
        studentId, studentUid, studentName: name, oldStatus, newStatus,
        oldServicePoints: raw.servicePoints ?? null, performedBy: uid,
        createdAt: FieldValue.serverTimestamp(),
      });
    });
    const audit = (await auditRef.get()).data()!;
    if (audit.status === "completed") return {success: true};
    try {
      const current = await recordRef.get();
      // On retry, the original call may have succeeded before logging failed.
      if (statusKey(current.get("attendanceStatus")) !== newStatus) {
        const authorization = request.rawRequest.get("Authorization");
        if (!authorization) {
          throw new HttpsError("unauthenticated", "Missing login token.");
        }
        const project = getApp().options.projectId ??
          process.env.GCLOUD_PROJECT;
        if (!project) {
          throw new HttpsError("internal", "Firebase project ID is missing.");
        }
        const endpoint = `https://${region}-${project}.cloudfunctions.net/` +
          "updateAttendanceStatus";
        const headers: Record<string, string> = {
          "Content-Type": "application/json", "Authorization": authorization,
        };
        const appCheck = request.rawRequest.get("X-Firebase-AppCheck");
        if (appCheck) headers["X-Firebase-AppCheck"] = appCheck;
        const response = await fetch(endpoint, {
          method: "POST", headers,
          body: JSON.stringify({data: {
            eventId, studentId, attendanceStatus: newStatus,
          }}),
          signal: AbortSignal.timeout(120000),
        });
        const result = await response.json() as {
          error?: {message?: string};
        };
        if (!response.ok || result.error) {
          throw new HttpsError("failed-precondition",
            result.error?.message ?? "Attendance update was rejected.");
        }
      }
      const updated = await recordRef.get();
      if (!updated.exists ||
        statusKey(updated.get("attendanceStatus")) !== newStatus) {
        throw new HttpsError(
          "aborted", "Attendance changed. Refresh and retry.",
        );
      }
      const oldPoints = audit.oldServicePoints;
      const newPoints = updated.get("servicePoints") ?? null;
      const pointsText = oldPoints === newPoints ? "" :
        `; Service points: ${readable(oldPoints)} → ${readable(newPoints)}`;
      const transition = audit.oldStatus === newStatus ?
        `was already ${statusLabel(newStatus)}; no status change made` :
        `changed from ${statusLabel(audit.oldStatus)} ` +
        `to ${statusLabel(newStatus)}`;
      await auditRef.update({
        action: `Attendance record of ${audit.studentName} ` +
          `(${audit.studentId}) ${transition} ` +
          `for event “${audit.eventName}”` + pointsText,
        status: "completed", newServicePoints: newPoints,
        completedAt: FieldValue.serverTimestamp(),
      });
      return {success: true};
    } catch (error) {
      await auditRef.update({
        status: "failed", updatedAt: FieldValue.serverTimestamp(),
      }).catch(() => undefined);
      if (error instanceof HttpsError) throw error;
      console.error("Audited attendance update failed:", error);
      throw new HttpsError("internal",
        "Update or logging failed. Retry to finish the operation.");
    }
  },
);
/** Deletes an event and its descendants while preserving audit history. */
export const deleteEvent = onCall(
  {region, timeoutSeconds: 540, memory: "512MiB", maxInstances: 5},
  async (request) => {
    await assertMaintenanceAvailable();
    if (!request.auth) {
      throw new HttpsError("unauthenticated", "You must be logged in.");
    }
    const uid = request.auth.uid;
    await verifyAdmin(uid);
    const eventId = documentId(request.data?.eventId);
    const db = getFirestore();
    const ref = db.collection("events").doc(eventId);
    const audit = db.collection("audit_logs").doc();
    let title = eventId;
    try {
      await db.runTransaction(async (transaction) => {
        const event = await transaction.get(ref);
        title = String(
          event.get("eventName") ?? event.get("name") ?? eventId,
        );
        transaction.create(audit, {
          action: `Deletion requested for event titled “${title}”`,
          actionType: "eventDeleted", eventId, eventName: title,
          performedBy: uid, status: "processing",
          createdAt: FieldValue.serverTimestamp(),
        });
        if (event.exists) {
          transaction.update(ref, {
            status: "deleting", attendancePhase: "closed", updatedBy: uid,
            updatedAt: FieldValue.serverTimestamp(),
          });
        }
      });
      await db.recursiveDelete(ref);
      const shards = await db.collection("attendanceCounterShards")
        .where("eventId", "==", eventId).get();
      const shardBatch = db.batch();
      for (const shard of shards.docs) shardBatch.delete(shard.ref);
      await shardBatch.commit();
      await audit.update({
        action: `Deleted event titled “${title}” and its nested records`,
        status: "completed", completedAt: FieldValue.serverTimestamp(),
      });
      return {success: true, eventId};
    } catch (error) {
      await audit.update({
        action: `Deletion failed for event titled “${title}”; ` +
          "retry required",
        status: "failed", updatedAt: FieldValue.serverTimestamp(),
      }).catch(() => undefined);
      if (error instanceof HttpsError) throw error;
      console.error("Event deletion failed:", {eventId, error});
      throw new HttpsError("internal", "Retry to finish deleting the event.");
    }
  },
);
