import "./global_options";
import {getAuth} from "firebase-admin/auth";
import {getFirestore} from "firebase-admin/firestore";
import {defineString} from "firebase-functions/params";
import {HttpsError, onCall} from "firebase-functions/v2/https";

const firebaseWebApiKey = defineString("ATLAS_WEB_API_KEY");

interface AdminLoginData {
  adminId?: unknown;
  password?: unknown;
}

interface PasswordResponse {
  localId?: string;
  error?: {
    message?: string;
  };
}

/**
 * Returns a required trimmed string.
 *
 * @param {unknown} value Untrusted input value.
 * @param {string} label User-facing field label.
 * @return {string} Validated string.
 */
function requiredText(value: unknown, label: string): string {
  if (typeof value !== "string" || value.trim().length === 0) {
    throw new HttpsError(
      "invalid-argument",
      `${label} is required.`
    );
  }

  return value.trim();
}

/**
 * Validates a password without changing its contents.
 *
 * @param {unknown} value Untrusted password value.
 * @return {string} Original password.
 */
function requiredPassword(value: unknown): string {
  if (typeof value !== "string" || value.length === 0) {
    throw new HttpsError(
      "invalid-argument",
      "Password is required."
    );
  }

  if (value.length < 8 || value.length > 128) {
    throw new HttpsError(
      "invalid-argument",
      "Invalid Admin ID or password."
    );
  }

  return value;
}

/**
 * Converts a provider error into a safe callable error.
 *
 * @param {string} providerCode Authentication provider error.
 * @return {HttpsError} Safe client-facing error.
 */
function loginError(providerCode: string): HttpsError {
  const code = providerCode.split(" : ")[0].trim();

  if (code === "TOO_MANY_ATTEMPTS_TRY_LATER") {
    return new HttpsError(
      "resource-exhausted",
      "Too many login attempts. Please wait and try again."
    );
  }

  if (code === "USER_DISABLED") {
    return new HttpsError(
      "permission-denied",
      "This administrator account is disabled."
    );
  }

  if (
    code === "API_KEY_INVALID" ||
    code === "API_KEY_SERVICE_BLOCKED" ||
    code === "PROJECT_NUMBER_MISMATCH"
  ) {
    return new HttpsError(
      "failed-precondition",
      "The ATLAS login service is not configured correctly."
    );
  }

  if (code === "OPERATION_NOT_ALLOWED") {
    return new HttpsError(
      "failed-precondition",
      "Email and password authentication is not enabled."
    );
  }

  return new HttpsError(
    "unauthenticated",
    "Invalid Admin ID or password."
  );
}

/**
 * Checks whether a value is an administrator role.
 *
 * @param {unknown} value Stored role value.
 * @return {boolean} Whether the role permits administrator access.
 */
function isAdminRole(value: unknown): boolean {
  return value === "admin" || value === "superAdmin";
}

/**
 * Normalizes a stored account identifier.
 *
 * @param {unknown} value Stored identifier value.
 * @return {string} Normalized identifier.
 */
function normalizeId(value: unknown): string {
  return typeof value === "string" ?
    value.trim().toUpperCase() :
    "";
}

/**
 * Authenticates an administrator by ID and password.
 *
 * Password verification uses Firebase Authentication.
 * Administrator records must exist and explicitly be active.
 */
export const loginAdminWithId = onCall(
  {
    region: "asia-southeast1",
    timeoutSeconds: 30,
    memory: "256MiB",
    cpu: "gcf_gen1",
    maxInstances: 5,
  },
  async (request) => {
    const input = request.data as AdminLoginData | undefined;

    const adminId = requiredText(
      input?.adminId,
      "Admin ID"
    ).toUpperCase();

    const password = requiredPassword(input?.password);

    if (!/^[A-Z0-9-]{3,30}$/.test(adminId)) {
      throw new HttpsError(
        "invalid-argument",
        "Enter a valid Admin ID."
      );
    }

    const db = getFirestore();
    const auth = getAuth();

    try {
      const mappingSnapshot = await db
        .collection("admin_ids")
        .doc(adminId)
        .get();

      if (!mappingSnapshot.exists) {
        console.warn("Admin login mapping is missing.", {adminId});
        throw loginError("");
      }

      const mappedUid = mappingSnapshot.data()?.uid;

      if (
        typeof mappedUid !== "string" ||
        mappedUid.trim().length === 0
      ) {
        console.warn("Admin login mapping has no valid UID.", {
          adminId,
        });

        throw loginError("");
      }

      const uid = mappedUid.trim();

      const [authUser, userSnapshot, adminSnapshot] =
        await Promise.all([
          auth.getUser(uid),
          db.collection("users").doc(uid).get(),
          db.collection("admins").doc(uid).get(),
        ]);

      const userData = userSnapshot.data();
      const adminData = adminSnapshot.data();

      const userRole = userData?.role;
      const adminRole = adminData?.role;

      const validAccount =
        userSnapshot.exists &&
        adminSnapshot.exists &&
        isAdminRole(userRole) &&
        isAdminRole(adminRole) &&
        userRole === adminRole &&
        userData?.isActive === true &&
        adminData?.isActive === true &&
        normalizeId(userData?.accountId) === adminId &&
        normalizeId(adminData?.adminId) === adminId;

      if (!validAccount) {
        console.warn("Admin account records failed validation.", {
          adminId,
          uid,
          userExists: userSnapshot.exists,
          adminExists: adminSnapshot.exists,
          userRole: userRole ?? null,
          adminRole: adminRole ?? null,
          userActive: userData?.isActive === true,
          adminActive: adminData?.isActive === true,
          userIdMatches:
            normalizeId(userData?.accountId) === adminId,
          adminIdMatches:
            normalizeId(adminData?.adminId) === adminId,
        });

        throw new HttpsError(
          "permission-denied",
          "This account is not an active administrator account."
        );
      }

      if (authUser.disabled) {
        throw new HttpsError(
          "permission-denied",
          "This administrator account is disabled."
        );
      }

      const email = authUser.email;

      if (!email || email.trim().length === 0) {
        throw new HttpsError(
          "failed-precondition",
          "This administrator has no authentication email."
        );
      }

      const apiKey = firebaseWebApiKey.value().trim();

      if (apiKey.length === 0) {
        throw new HttpsError(
          "failed-precondition",
          "The ATLAS login service is not configured correctly."
        );
      }

      const endpoint =
        "https://identitytoolkit.googleapis.com/v1/" +
        "accounts:signInWithPassword?key=" +
        encodeURIComponent(apiKey);

      const response = await fetch(endpoint, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          email,
          password,
          returnSecureToken: true,
        }),
        signal: AbortSignal.timeout(15000),
      });

      const responseData =
        await response.json() as PasswordResponse;

      if (!response.ok) {
        const providerCode =
          responseData.error?.message ?? "UNKNOWN";

        console.warn("Admin password verification rejected.", {
          adminId,
          providerCode,
          status: response.status,
        });

        throw loginError(providerCode);
      }

      if (responseData.localId !== uid) {
        throw new HttpsError(
          "internal",
          "ATLAS could not verify the administrator account."
        );
      }

      const role = userRole === "superAdmin" ?
        "superAdmin" :
        "admin";

      const customToken = await auth.createCustomToken(uid, {
        role,
        accountId: adminId,
      });

      return {
        success: true,
        customToken,
      };
    } catch (error) {
      if (error instanceof HttpsError) {
        throw error;
      }

      const errorDetails = error as {
        code?: string;
        name?: string;
      };

      if (errorDetails.code === "auth/user-not-found") {
        console.warn("Mapped administrator Auth user is missing.", {
          adminId,
        });

        throw loginError("");
      }

      if (errorDetails.code === "auth/user-disabled") {
        throw new HttpsError(
          "permission-denied",
          "This administrator account is disabled."
        );
      }

      if (
        errorDetails.name === "TimeoutError" ||
        errorDetails.name === "AbortError"
      ) {
        throw new HttpsError(
          "deadline-exceeded",
          "Login took too long. Please try again."
        );
      }

      console.error("Administrator login failed.", {
        adminId,
        code: errorDetails.code ?? "UNKNOWN",
        message: error instanceof Error ?
          error.message :
          "Unknown error",
      });

      throw new HttpsError(
        "internal",
        "ATLAS could not complete login. Please try again."
      );
    }
  }
);
