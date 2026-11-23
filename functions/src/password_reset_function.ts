import "./global_options";
import {getAuth} from "firebase-admin/auth";
import {
  FieldValue,
  getFirestore,
} from "firebase-admin/firestore";
import {
  HttpsError,
  onCall,
} from "firebase-functions/v2/https";

interface PasswordResetData {
  studentId?: unknown;
  recoveryEmail?: unknown;
}

/**
 * Normalizes and validates an ATLAS Student ID.
 *
 * @param {unknown} value Student ID supplied by the request.
 * @return {string} Normalized and validated Student ID.
 */
function normalizeStudentId(value: unknown): string {
  if (typeof value !== "string") {
    throw new HttpsError(
      "invalid-argument",
      "Student ID is required."
    );
  }

  const studentId = value.trim().toUpperCase();

  if (!/^\d{2}-\d{5}$/.test(studentId)) {
    throw new HttpsError(
      "invalid-argument",
      "Use the Student ID format 23-12345."
    );
  }

  return studentId;
}

/**
 * Normalizes and validates a recovery email address.
 *
 * @param {unknown} value Recovery email supplied by the request.
 * @return {string} Normalized and validated recovery email.
 */
function normalizeRecoveryEmail(value: unknown): string {
  if (typeof value !== "string") {
    throw new HttpsError(
      "invalid-argument",
      "Recovery email is required."
    );
  }

  const email = value.trim().toLowerCase();

  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) {
    throw new HttpsError(
      "invalid-argument",
      "Enter a valid recovery email address."
    );
  }

  return email;
}

/**
 * Creates the internal Firebase Authentication email.
 *
 * @param {string} studentId Normalized ATLAS Student ID.
 * @return {string} Internal Firebase Authentication email.
 */
function createStudentInternalEmail(
  studentId: string
): string {
  const safeId = studentId
    .toLowerCase()
    .replace(/[^a-z0-9]/g, "");

  return `${safeId}@students.atlas.invalid`;
}

/**
 * Returns a response that does not reveal account existence.
 *
 * @return {{success: true, message: string}} Generic response.
 */
function genericResetResponse(): {
  success: true;
  message: string;
  } {
  return {
    success: true,
    message:
      "If the details match an ATLAS account, " +
      "a reset email will be sent.",
  };
}

/**
 * Verifies the recovery information and sends a reset link.
 */
export const requestStudentPasswordReset = onCall(
  {
    region: "asia-southeast1",
    timeoutSeconds: 60,
    memory: "256MiB",
  },
  async (request) => {
    const data = request.data as PasswordResetData;

    const studentId = normalizeStudentId(
      data.studentId
    );

    const recoveryEmail = normalizeRecoveryEmail(
      data.recoveryEmail
    );

    const db = getFirestore();

    try {
      /*
       * Locate the Firebase UID assigned to the Student ID.
       */
      const idSnapshot = await db
        .collection("student_ids")
        .doc(studentId)
        .get();

      if (!idSnapshot.exists) {
        return genericResetResponse();
      }

      const uid = idSnapshot.data()?.uid;

      if (
        typeof uid !== "string" ||
        uid.trim().length === 0
      ) {
        return genericResetResponse();
      }

      /*
       * Read the student's account information.
       */
      const userSnapshot = await db
        .collection("users")
        .doc(uid)
        .get();

      if (!userSnapshot.exists) {
        return genericResetResponse();
      }

      const user = userSnapshot.data() ?? {};

      const storedEmail =
        typeof user.recoveryEmail === "string" ?
          user.recoveryEmail.trim().toLowerCase() :
          "";

      const isStudent = user.role === "student";
      const isActive = user.isActive === true;

      /*
       * Keep the response generic when the supplied details
       * do not match an active student account.
       */
      if (
        !isStudent ||
        !isActive ||
        storedEmail !== recoveryEmail
      ) {
        return genericResetResponse();
      }

      /*
       * Firebase Authentication uses an internal email made
       * from the Student ID.
       */
      const internalEmail =
        createStudentInternalEmail(studentId);

      const resetLink = await getAuth()
        .generatePasswordResetLink(internalEmail);

      /*
       * The Firebase Trigger Email extension monitors the
       * "mail" collection and delivers this message through
       * the configured SMTP provider.
       */
      await db.collection("mail").add({
        to: recoveryEmail,

        message: {
          subject: "Reset your ATLAS password",

          text:
            "A password reset was requested for your " +
            `ATLAS account (${studentId}).\n\n` +
            "Open this link to choose a new password:\n" +
            `${resetLink}\n\n` +
            "If you did not request this password reset, " +
            "you can ignore this email.",

          html:
            "<p>A password reset was requested for your " +
            `ATLAS account (<strong>${studentId}</strong>).` +
            "</p>" +
            `<p><a href="${resetLink}">` +
            "Reset your ATLAS password</a></p>" +
            "<p>If you did not request this password " +
            "reset, you can ignore this email.</p>",
        },

        atlasMetadata: {
          type: "studentPasswordReset",
          studentId: studentId,
          uid: uid,
        },

        createdAt: FieldValue.serverTimestamp(),
      });

      /*
       * Record the successful recovery request.
       */
      await db.collection("audit_logs").add({
        action: "studentPasswordResetRequested",
        studentId: studentId,
        uid: uid,
        createdAt: FieldValue.serverTimestamp(),
      });

      return genericResetResponse();
    } catch (error) {
      console.error(
        "Password reset request failed:",
        error
      );

      /*
       * Do not expose whether the account exists or which
       * part of the verification failed.
       */
      return genericResetResponse();
    }
  }
);
