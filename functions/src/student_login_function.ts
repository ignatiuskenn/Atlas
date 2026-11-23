import {assertMaintenanceAvailable} from "./maintenance_access";
import "./global_options";
import {getAuth} from "firebase-admin/auth";
import {getFirestore} from "firebase-admin/firestore";
import {defineString} from "firebase-functions/params";
import {HttpsError, onCall} from "firebase-functions/v2/https";

const firebaseWebApiKey = defineString("ATLAS_WEB_API_KEY");

interface StudentLoginData {
  studentId?: unknown;
  password?: unknown;
}

interface PasswordSignInResponse {
  localId?: string;
}

interface FirebaseRestError {
  error?: {
    message?: string;
  };
}

/**
 * Normalizes and validates a Student ID.
 *
 * @param {unknown} value Untrusted callable value.
 * @return {string} Normalized Student ID.
 */
function requiredStudentId(value: unknown): string {
  if (typeof value !== "string") {
    throw new HttpsError(
      "invalid-argument",
      "Student ID and password are required."
    );
  }

  const studentId = value.trim().toUpperCase();

  if (!/^\d{2}-\d{5}$/.test(studentId)) {
    throw new HttpsError(
      "invalid-argument",
      "Enter a valid Student ID using the format 23-12345."
    );
  }

  return studentId;
}

/**
 * Validates a submitted password without logging its value.
 *
 * @param {unknown} value Untrusted callable value.
 * @return {string} Validated password.
 */
function requiredPassword(value: unknown): string {
  if (
    typeof value !== "string" ||
    value.length === 0 ||
    value.length > 128
  ) {
    throw new HttpsError(
      "invalid-argument",
      "Student ID and password are required."
    );
  }

  return value;
}

/**
 * Converts Identity Toolkit failures into a generic login failure.
 *
 * @param {string} providerMessage Identity Toolkit error code.
 * @return {HttpsError} Safe callable error.
 */
function loginFailure(providerMessage: string): HttpsError {
  if (providerMessage === "TOO_MANY_ATTEMPTS_TRY_LATER") {
    return new HttpsError(
      "resource-exhausted",
      "Too many login attempts. Please wait and try again."
    );
  }

  if (providerMessage === "USER_DISABLED") {
    return new HttpsError(
      "permission-denied",
      "This student account is disabled."
    );
  }

  return new HttpsError(
    "unauthenticated",
    "Invalid Student ID or password."
  );
}

/**
 * Authenticates a student using Student ID and password.
 *
 * Firebase Authentication stores the student's real recovery email. The
 * function resolves that email privately and verifies the password through
 * the Firebase Authentication REST endpoint. Only a custom token is returned.
 */
export const loginStudentWithId = onCall(
  {
    region: "asia-southeast1",
    timeoutSeconds: 30,
    memory: "256MiB",
  },
  async (request) => {
    await assertMaintenanceAvailable();
    if (request.auth) {
      throw new HttpsError(
        "failed-precondition",
        "Log out before starting another login."
      );
    }

    const data = request.data as StudentLoginData;
    const studentId = requiredStudentId(data?.studentId);
    const password = requiredPassword(data?.password);
    const db = getFirestore();

    try {
      const idSnapshot = await db
        .collection("student_ids")
        .doc(studentId)
        .get();

      if (!idSnapshot.exists) {
        throw loginFailure("");
      }

      const uid = idSnapshot.data()?.uid;

      if (typeof uid !== "string" || uid.trim().length === 0) {
        throw loginFailure("");
      }

      const [authUser, userSnapshot] = await Promise.all([
        getAuth().getUser(uid),
        db.collection("users").doc(uid).get(),
      ]);

      const userData = userSnapshot.data();

      if (
        !userSnapshot.exists ||
        userData?.role !== "student" ||
        userData?.isActive !== true ||
        userData?.accountId !== studentId
      ) {
        throw new HttpsError(
          "permission-denied",
          "This account is not an active student account."
        );
      }

      const email = authUser.email?.trim().toLowerCase();

      if (!email) {
        throw new HttpsError(
          "failed-precondition",
          "This student account does not have an authentication email."
        );
      }

      const endpoint =
        "https://identitytoolkit.googleapis.com/v1/" +
        "accounts:signInWithPassword?key=" +
        encodeURIComponent(firebaseWebApiKey.value());

      const response = await fetch(endpoint, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          email: email,
          password: password,
          returnSecureToken: true,
        }),
      });

      const responseData = await response.json() as
        PasswordSignInResponse & FirebaseRestError;

      if (!response.ok) {
        throw loginFailure(responseData.error?.message ?? "");
      }

      if (responseData.localId !== uid) {
        throw new HttpsError(
          "internal",
          "ATLAS could not verify the student account."
        );
      }

      const customToken = await getAuth().createCustomToken(uid, {
        role: "student",
        accountId: studentId,
      });

      return {
        success: true,
        customToken: customToken,
      };
    } catch (error) {
      if (error instanceof HttpsError) {
        throw error;
      }

      console.error(
        `Student login failed for ${studentId}:`,
        error instanceof Error ? error.message : "Unknown error"
      );

      throw new HttpsError(
        "internal",
        "ATLAS could not complete login. Please try again."
      );
    }
  }
);
