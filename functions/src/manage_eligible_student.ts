import "./global_options";
import {FieldValue, getFirestore} from "firebase-admin/firestore";
import {HttpsError, onCall} from "firebase-functions/v2/https";

interface ManageEligibleStudentData {
  studentId?: unknown;
  action?: unknown;
  values?: unknown;
}

interface EligibleStudentValues {
  firstName: string;
  middleName: string;
  lastName: string;
  yearLevel: number;
  section: string;
}

/**
 * Returns a required trimmed string.
 *
 * @param {unknown} value Untrusted value.
 * @param {string} fieldName Field name for validation errors.
 * @return {string} Validated string.
 */
function requiredString(value: unknown, fieldName: string): string {
  if (typeof value !== "string" || value.trim().length === 0) {
    throw new HttpsError(
      "invalid-argument",
      `${fieldName} is required.`
    );
  }

  return value.trim();
}

/**
 * Validates editable eligible-student fields.
 *
 * @param {unknown} value Untrusted values object.
 * @return {EligibleStudentValues} Validated editable values.
 */
function requiredValues(value: unknown): EligibleStudentValues {
  if (typeof value !== "object" || value === null) {
    throw new HttpsError(
      "invalid-argument",
      "Eligible-student details are required."
    );
  }

  const data = value as Record<string, unknown>;
  const firstName = requiredString(data.firstName, "First name");
  const lastName = requiredString(data.lastName, "Last name");
  const section = requiredString(data.section, "Section").toUpperCase();
  const middleName = typeof data.middleName === "string" ?
    data.middleName.trim() :
    "";
  const yearLevel = data.yearLevel;

  if (
    typeof yearLevel !== "number" ||
    !Number.isInteger(yearLevel) ||
    yearLevel < 1 ||
    yearLevel > 4
  ) {
    throw new HttpsError(
      "invalid-argument",
      "Year level must be between 1 and 4."
    );
  }

  return {
    firstName: firstName,
    middleName: middleName,
    lastName: lastName,
    yearLevel: yearLevel,
    section: section,
  };
}

/**
 * Verifies an active administrator account.
 *
 * @param {string} uid Firebase Authentication UID.
 * @return {Promise<void>} Resolves for an authorized administrator.
 */
async function verifyAdministrator(uid: string): Promise<void> {
  const snapshot = await getFirestore().collection("users").doc(uid).get();
  const data = snapshot.data();
  const role = data?.role;

  if (
    !snapshot.exists ||
    data?.isActive !== true ||
    (role !== "admin" && role !== "superAdmin")
  ) {
    throw new HttpsError(
      "permission-denied",
      "Only an active admin or superAdmin can manage eligible students."
    );
  }
}

/**
 * Updates or deletes one eligible-student record.
 */
export const manageEligibleStudent = onCall(
  {
    region: "asia-southeast1",
    timeoutSeconds: 60,
    memory: "256MiB",
  },
  async (request) => {
    if (!request.auth) {
      throw new HttpsError(
        "unauthenticated",
        "You must be logged in as an administrator."
      );
    }

    await verifyAdministrator(request.auth.uid);

    const input = request.data as ManageEligibleStudentData;
    const studentId = requiredString(
      input?.studentId,
      "Student ID"
    ).toUpperCase();
    const action = requiredString(input?.action, "Action");

    if (action !== "update" && action !== "delete") {
      throw new HttpsError("invalid-argument", "Unsupported action.");
    }

    const db = getFirestore();
    const eligibleReference = db
      .collection("eligible_students")
      .doc(studentId);
    const eligibleSnapshot = await eligibleReference.get();

    if (!eligibleSnapshot.exists) {
      throw new HttpsError(
        "not-found",
        "The eligible student was not found."
      );
    }

    const eligibleData = eligibleSnapshot.data();
    const claimedBy = typeof eligibleData?.claimedBy === "string" ?
      eligibleData.claimedBy.trim() :
      "";

    if (action === "delete") {
      if (claimedBy.length > 0) {
        throw new HttpsError(
          "failed-precondition",
          "This student already registered. Delete the account from " +
            "Student Details instead."
        );
      }

      const batch = db.batch();
      batch.delete(eligibleReference);
      batch.set(db.collection("audit_logs").doc(), {
        action: "eligibleStudentDeleted",
        studentId: studentId,
        performedBy: request.auth.uid,
        createdAt: FieldValue.serverTimestamp(),
      });
      await batch.commit();

      return {success: true, action: action, studentId: studentId};
    }

    const values = requiredValues(input.values);
    const displayName = [
      values.firstName,
      values.middleName,
      values.lastName,
    ].filter((part) => part.length > 0).join(" ");
    const batch = db.batch();

    batch.set(
      eligibleReference,
      {
        ...values,
        updatedAt: FieldValue.serverTimestamp(),
      },
      {merge: true}
    );

    if (claimedBy.length > 0) {
      batch.set(
        db.collection("students").doc(claimedBy),
        {
          ...values,
          updatedAt: FieldValue.serverTimestamp(),
        },
        {merge: true}
      );
      batch.set(
        db.collection("users").doc(claimedBy),
        {
          displayName: displayName,
          updatedAt: FieldValue.serverTimestamp(),
        },
        {merge: true}
      );
    }

    batch.set(db.collection("audit_logs").doc(), {
      action: "eligibleStudentUpdated",
      studentId: studentId,
      targetUid: claimedBy.length > 0 ? claimedBy : null,
      performedBy: request.auth.uid,
      createdAt: FieldValue.serverTimestamp(),
    });
    await batch.commit();

    return {success: true, action: action, studentId: studentId};
  }
);
