import {
  assertMaintenanceAvailable, withMaintenanceWrite,
} from "./maintenance_access";
/* eslint-disable require-jsdoc, valid-jsdoc */
import "./global_options";
import {getAuth} from "firebase-admin/auth";
import {
  DocumentReference,
  FieldValue,
  getFirestore,
  QueryDocumentSnapshot,
} from "firebase-admin/firestore";
import {HttpsError, onCall} from "firebase-functions/v2/https";
/** Validates required text.
 * @param {unknown} value Input.
 * @param {string} label Field name.
 * @return {string} Validated text.
 */
function text(value: unknown, label: string): string {
  if (typeof value !== "string" || !value.trim()) {
    throw new HttpsError("invalid-argument", `${label} is required.`);
  }
  return value.trim();
}
/** Checks active administrator access.
 * @param {string} uid Caller UID.
 * @return {Promise<void>} Authorization result.
 */
async function authorize(uid: string): Promise<void> {
  const user = await getFirestore().collection("users").doc(uid).get();
  if (!user.exists || user.get("isActive") !== true ||
      !["admin", "superAdmin"].includes(user.get("role"))) {
    throw new HttpsError("permission-denied", "Active administrator required.");
  }
}
/** Gets a student's readable name.
 * @param {Record<string, unknown>} data Profile.
 * @return {string} Name.
 */
function name(data: Record<string, unknown>): string {
  return [data.firstName, data.middleName, data.lastName]
    .filter((v) => typeof v === "string" && v.trim()).join(" ");
}
/** Validates an account identifier.
 * @param {unknown} value Input.
 * @return {string} Normalized identifier.
 */
function accountId(value: unknown): string {
  const id = text(value, "Student ID").toUpperCase();
  if (!/^[A-Z0-9-]{3,30}$/.test(id)) {
    throw new HttpsError("invalid-argument",
      "Student ID must be 3 to 30 letters, numbers, or hyphens.");
  }
  return id;
}
/** Validates editable profile fields.
 * @param {Record<string, unknown>} input Input.
 * @return {Record<string, unknown>} Validated fields.
 */
function profileFields(input: Record<string, unknown>):
    Record<string, unknown> {
  const fields = {
    firstName: text(input.firstName, "First name"),
    middleName: typeof input.middleName === "string" ?
      input.middleName.trim() : "",
    lastName: text(input.lastName, "Last name"),
    section: text(input.section, "Section").toUpperCase(),
    yearLevel: Number(input.yearLevel),
  };
  if (!Number.isInteger(fields.yearLevel) ||
      fields.yearLevel < 1 || fields.yearLevel > 4) {
    throw new HttpsError("invalid-argument", "Year level must be 1 to 4.");
  }
  return fields;
}
export const updateStudentDetails = onCall(
  {region: "asia-southeast1", timeoutSeconds: 120, memory: "256MiB"},
  async (request) => {
    return withMaintenanceWrite(request.auth?.uid, async () => {
      await assertMaintenanceAvailable();
      if (!request.auth) {
        throw new HttpsError("unauthenticated", "Login required.");
      }
      const actor = request.auth.uid;
      await authorize(actor);
      const input = request.data ?? {};
      const uid = text(input.uid, "UID");
      const oldId = accountId(input.studentId);
      const newId = accountId(input.newStudentId ?? oldId);
      const updates = {...profileFields(input), studentId: newId};
      const db = getFirestore();
      const identityMap = await db.collection("student_ids").doc(oldId).get();
      const recordId = String(identityMap.get("studentRecordId") ??
        identityMap.get("uid") ?? uid);
      const accountUid = identityMap.get("uid") as string | null;
      if (uid !== recordId && uid !== accountUid) {
        throw new HttpsError("failed-precondition",
          "The student identity changed. Refresh and try again.");
      }
      const student = db.collection("students").doc(recordId);
      const user = db.collection("users").doc(accountUid || recordId);
      const privateRef = db.collection("student_private")
        .doc(accountUid || recordId);
      const oldMap = db.collection("student_ids").doc(oldId);
      const newMap = db.collection("student_ids").doc(newId);
      const oldEligible = db.collection("eligible_students").doc(oldId);
      const newEligible = db.collection("eligible_students").doc(newId);
      const audit = db.collection("audit_logs").doc();
      await db.runTransaction(async (tx) => {
        const [profile, userDoc, eligibleDoc, mappingDoc, privateDoc] =
        await Promise.all([
          tx.get(student), tx.get(user), tx.get(oldEligible),
          tx.get(oldMap), tx.get(privateRef),
        ]);
        if (!profile.exists || (accountUid && !userDoc.exists)) {
          throw new HttpsError("not-found", "Student account not found.");
        }
        const before = profile.data()!;
        if (String(before.studentId).trim().toUpperCase() !== oldId ||
          before.accountStatus === "deleting" ||
          ["admin", "superAdmin"].includes(userDoc.get("role"))) {
          throw new HttpsError("failed-precondition",
            "Student identity changed. Refresh and try again.");
        }
        if ((mappingDoc.exists && (mappingDoc.get("studentRecordId") ??
          mappingDoc.get("uid")) !== recordId) ||
          (eligibleDoc.get("claimedBy") &&
          eligibleDoc.get("claimedBy") !== accountUid)) {
          throw new HttpsError("failed-precondition",
            "The existing Student ID belongs to another account.");
        }
        const changes = Object.keys(updates).filter((key) =>
          String(before[key] ?? "") !==
        String((updates as Record<string, unknown>)[key] ?? ""));
        if (!changes.length) return;
        const linked = new Map<string,
        QueryDocumentSnapshot>();
        const destinations = new Map<string,
        DocumentReference>();
        if (newId !== oldId) {
          const [targetMap, targetEligible, duplicateStudents, duplicateUsers] =
          await Promise.all([
            tx.get(newMap), tx.get(newEligible),
            tx.get(db.collection("students")
              .where("studentId", "==", newId).limit(1)),
            tx.get(db.collection("users")
              .where("accountId", "==", newId).limit(1)),
          ]);
          if (targetMap.exists || targetEligible.exists ||
            !duplicateStudents.empty || !duplicateUsers.empty) {
            throw new HttpsError("already-exists",
              "That Student ID is already used.");
          }
          // Query only the changing ID; no scans of entire collections.
          const records = await Promise.all([
            tx.get(db.collectionGroup("attendance")
              .where("studentId", "==", oldId).limit(451)),
            tx.get(db.collectionGroup("excuses")
              .where("studentId", "==", oldId).limit(451)),
            ...["excuseLetters", "notifications", "offlineAttendanceRequests",
              "face_change_requests"]
              .map((collection) => tx.get(db.collection(collection)
                .where("studentId", "==", oldId).limit(451))),
          ]);
          for (const group of records) {
            for (const record of group.docs) {
              const owner = record.get("studentUid") ?? record.get("uid");
              if (owner && owner !== accountUid && owner !== recordId) {
                throw new HttpsError("failed-precondition",
                  "A linked record belongs to another student.");
              }
              linked.set(record.ref.path, record);
            }
          }
          // Attendance may use the Student ID as its document key.
          let writes = 8;
          for (const record of linked.values()) {
            if (record.ref.parent.id === "attendance" &&
              record.id === oldId) {
              const target = record.ref.parent.doc(newId);
              destinations.set(record.ref.path, target);
              writes += 2;
            } else {
              writes++;
            }
          }
          // Keep the entire migration atomic and below 500 writes.
          if (writes > 450) {
            throw new HttpsError("failed-precondition",
              "This account has too many linked records for an atomic ID " +
            "change. An administrator migration is required.");
          }
          const targetDocs = await Promise.all(
            [...destinations.values()].map((ref) => tx.get(ref)));
          if (targetDocs.some((doc) => doc.exists)) {
            throw new HttpsError("already-exists",
              "Attendance already exists under the new Student ID.");
          }
        }
        const timestamp = FieldValue.serverTimestamp();
        tx.update(student, {...updates, updatedAt: timestamp});
        if (accountUid) {
          tx.update(user, {displayName: name(updates), accountId: newId,
            studentId: newId,
            updatedAt: timestamp});
        }
        if (privateDoc.exists && newId !== oldId) {
          tx.update(privateRef, {studentId: newId, updatedAt: timestamp});
        }
        if (newId !== oldId) {
          tx.create(newMap, {...mappingDoc.data(), uid: accountUid ?? null,
            studentRecordId: recordId, studentId: newId,
            updatedAt: timestamp});
          tx.delete(oldMap);
          if (eligibleDoc.exists) {
            tx.create(newEligible, {...eligibleDoc.data(), ...updates,
              updatedAt: timestamp});
            tx.delete(oldEligible);
          }
          for (const record of linked.values()) {
            const target = destinations.get(record.ref.path);
            if (target) {
              tx.create(target, {...record.data(), studentId: newId,
                updatedAt: timestamp});
              tx.delete(record.ref);
            } else {
              tx.update(record.ref, {studentId: newId, updatedAt: timestamp});
            }
          }
        } else if (eligibleDoc.exists) {
          tx.update(oldEligible, {...updates, updatedAt: timestamp});
        }
        const details = changes.map((key) =>
          `${key}: ${before[key] ?? "(empty)"} to ` +
        `${(updates as Record<string, unknown>)[key] || "(empty)"}`);
        tx.create(audit, {
          action: `Edited student ${name(before)} (${oldId}): ` +
          details.join("; "),
          actionType: "studentEdited", targetUid: uid, studentId: newId,
          previousStudentId: oldId, linkedRecordsUpdated: linked.size,
          before: Object.fromEntries(changes.map((key) =>
            [key, before[key] ?? null])),
          after: updates, performedBy: actor, createdAt: timestamp,
        });
      });
      return {success: true, uid, studentId: newId};
    });
  },
);
// Separate callable preserves the existing eligible create/delete backend.
export const updateEligibleStudentDetails = onCall(
  {region: "asia-southeast1", timeoutSeconds: 120, memory: "256MiB"},
  async (request) => {
    await assertMaintenanceAvailable();
    if (!request.auth) {
      throw new HttpsError("unauthenticated", "Login required.");
    }
    const actor = request.auth.uid;
    await authorize(actor);
    const input = request.data ?? {};
    const oldId = accountId(input.studentId);
    const values = input.values ?? {};
    const newId = accountId(values.newStudentId ?? oldId);
    const updates = {...profileFields(values), studentId: newId};
    const db = getFirestore();
    const oldRef = db.collection("eligible_students").doc(oldId);
    const newRef = db.collection("eligible_students").doc(newId);
    const audit = db.collection("audit_logs").doc();
    await db.runTransaction(async (tx) => {
      const [beforeDoc, mapping, registered] = await Promise.all([
        tx.get(oldRef), tx.get(db.collection("student_ids").doc(oldId)),
        tx.get(db.collection("students")
          .where("studentId", "==", oldId).limit(1)),
      ]);
      if (!beforeDoc.exists) {
        throw new HttpsError("not-found", "Eligible student not found.");
      }
      if (beforeDoc.get("claimedBy") || mapping.exists || !registered.empty) {
        throw new HttpsError("failed-precondition",
          "Edit registered accounts through Student Details.");
      }
      const before = beforeDoc.data()!;
      if (newId !== oldId) {
        const [target, targetMap, students, users] = await Promise.all([
          tx.get(newRef), tx.get(db.collection("student_ids").doc(newId)),
          tx.get(db.collection("students")
            .where("studentId", "==", newId).limit(1)),
          tx.get(db.collection("users")
            .where("accountId", "==", newId).limit(1)),
        ]);
        if (target.exists || targetMap.exists ||
            !students.empty || !users.empty) {
          throw new HttpsError("already-exists",
            "That Student ID is already used.");
        }
      }
      const changes = Object.keys(updates).filter((key) =>
        String(before[key] ?? "") !==
        String((updates as Record<string, unknown>)[key] ?? ""));
      if (!changes.length) return;
      const timestamp = FieldValue.serverTimestamp();
      if (newId === oldId) {
        tx.update(oldRef, {...updates, updatedAt: timestamp});
      } else {
        tx.create(newRef, {...before, ...updates, updatedAt: timestamp});
        tx.delete(oldRef);
      }
      const details = changes.map((key) =>
        `${key}: ${before[key] ?? "(empty)"} to ` +
        `${(updates as Record<string, unknown>)[key] || "(empty)"}`);
      tx.create(audit, {
        action: `Edited eligible student ${name(before)} (${oldId}): ` +
          details.join("; "),
        actionType: "eligibleStudentEdited", studentId: newId,
        previousStudentId: oldId, before, after: updates,
        performedBy: actor, createdAt: timestamp,
      });
    });
    return {success: true, studentId: newId};
  },
);
/** Auth-only deletion. Firestore and Storage cleanup happens in Flutter. */
export const deleteStudentAccount = onCall(
  {
    region: "asia-southeast1", timeoutSeconds: 60, memory: "256MiB",
    cpu: "gcf_gen1", concurrency: 1, minInstances: 0, maxInstances: 2,
  },
  async (request) => {
    await assertMaintenanceAvailable();
    if (!request.auth) {
      throw new HttpsError("unauthenticated", "Login required.");
    }
    const actor = request.auth.uid;
    const uid = text(request.data?.uid, "UID");
    const studentId = accountId(request.data?.studentId);
    const auditId = text(request.data?.deletionAuditId, "Deletion operation");
    if (uid === actor || uid.includes("/") || uid.length > 128 ||
        auditId.includes("/") || auditId.length > 250) {
      throw new HttpsError("permission-denied", "Invalid deletion target.");
    }
    const db = getFirestore();
    // Fixed-size authorization reads. No scans or Firestore writes.
    const [adminUser, adminProfile, profile, user, audit] = await db.getAll(
      db.collection("users").doc(actor),
      db.collection("admins").doc(actor),
      db.collection("students").doc(uid),
      db.collection("users").doc(uid),
      db.collection("audit_logs").doc(auditId),
    );
    const callerRole = adminUser.get("role");
    if (!adminUser.exists || !adminProfile.exists ||
        adminUser.get("isActive") !== true ||
        adminProfile.get("isActive") === false ||
        !["admin", "superAdmin"].includes(callerRole) ||
        (adminProfile.get("role") !== undefined &&
          adminProfile.get("role") !== callerRole)) {
      throw new HttpsError("permission-denied", "Active admin required.");
    }
    const matchingAudit = audit.exists &&
      audit.get("actionType") === "studentDeleted" &&
      audit.get("targetUid") === uid && audit.get("studentId") === studentId;
    // Support retries after the profiles were atomically removed.
    const completedRetry = !profile.exists && !user.exists && matchingAudit &&
      audit.get("status") === "completed" &&
      audit.get("dataCleaned") === true && audit.get("authDeleted") === true;
    const markedStudent = profile.exists && user.exists && matchingAudit &&
      user.get("role") === "student" && user.get("isActive") === false &&
      profile.get("studentId") === studentId &&
      profile.get("accountStatus") === "deleting" &&
      profile.get("deletionAuditId") === auditId;
    if (!markedStudent && !completedRetry) {
      throw new HttpsError("failed-precondition",
        "Mark the student for deletion in the app before deleting " +
        "Authentication.");
    }
    // No dataCleaned prerequisite: Auth deletion must not depend on a Storage
    // listing permission or an unrelated query/index succeeding first.
    try {
      const target = await getAuth().getUser(uid);
      if (["admin", "superAdmin"].includes(target.customClaims?.role)) {
        throw new HttpsError("permission-denied",
          "This endpoint cannot delete administrator accounts.");
      }
      await getAuth().deleteUser(uid);
    } catch (error) {
      if ((error as {code?: string}).code === "auth/user-not-found") {
        return {success: true, uid, alreadyDeleted: true};
      }
      if (error instanceof HttpsError) throw error;
      console.error("Auth-only student deletion failed", {uid, error});
      throw new HttpsError("internal",
        "Authentication deletion failed. Retry deletion from the app.");
    }
    return {success: true, uid};
  },
);
