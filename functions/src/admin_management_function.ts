import {
  assertMaintenanceAvailable, withMaintenanceWrite,
} from "./maintenance_access";
import "./global_options";
import {getAuth} from "firebase-admin/auth";
import {FieldValue, getFirestore} from "firebase-admin/firestore";
import {HttpsError, onCall} from "firebase-functions/v2/https";
interface CreateAdminData {
  adminId?: unknown;
  fullName?: unknown;
  position?: unknown;
  email?: unknown;
  password?: unknown;
}
interface DeleteAdminData {
  uid?: unknown;
  adminId?: unknown;
  deletionAuditId?: unknown;
}
/**
 * Returns a required trimmed string.
 *
 * @param {unknown} value Untrusted callable value.
 * @param {string} label User-facing field name.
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
 * Validates a password without trimming it.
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
      "The password must contain between 8 and 128 characters."
    );
  }
  return value;
}
/**
 * Verifies that the caller is an active super administrator.
 *
 * @param {string} uid Firebase Authentication UID.
 * @return {Promise<void>} Resolves after authorization succeeds.
 */
async function verifySuperAdmin(uid: string): Promise<void> {
  const snapshot = await getFirestore()
    .collection("users")
    .doc(uid)
    .get();
  if (
    !snapshot.exists ||
    snapshot.get("role") !== "superAdmin" ||
    snapshot.get("isActive") !== true
  ) {
    throw new HttpsError(
      "permission-denied",
      "Only the super administrator can manage administrator accounts."
    );
  }
}
/**
 * Creates an Authentication account and matching identity records.
 *
 * All Firestore records are created in one atomic batch.
 */
export const createAdminAccount = onCall(
  {
    region: "asia-southeast1",
    timeoutSeconds: 120,
    memory: "256MiB",
  },
  async (request) => {
    return withMaintenanceWrite(request.auth?.uid, async () => {
      await assertMaintenanceAvailable();
      const caller = request.auth;
      if (!caller) {
        throw new HttpsError(
          "unauthenticated",
          "You must be logged in."
        );
      }
      await verifySuperAdmin(caller.uid);
      const input = request.data as CreateAdminData | undefined;
      const adminId = requiredText(
        input?.adminId,
        "Admin ID"
      ).toUpperCase();
      const fullName = requiredText(input?.fullName, "Full name");
      const position = requiredText(input?.position, "Position");
      const email = requiredText(input?.email, "Email").toLowerCase();
      const password = requiredPassword(input?.password);
      if (!/^[A-Z0-9-]{3,30}$/.test(adminId)) {
        throw new HttpsError(
          "invalid-argument",
          "Use 3 to 30 letters, numbers, or hyphens for the Admin ID."
        );
      }
      // Firebase Authentication validates email format and uniqueness.
      const db = getFirestore();
      const auth = getAuth();
      const actorProfile = await db.collection("admins").doc(caller.uid).get();
      if (!actorProfile.exists || actorProfile.get("isActive") !== true ||
        actorProfile.get("role") !== "superAdmin") {
        throw new HttpsError(
          "permission-denied", "An active super administrator is required."
        );
      }
      const mappingReference = db.collection("admin_ids").doc(adminId);
      if ((await mappingReference.get()).exists) {
        throw new HttpsError(
          "already-exists",
          "That Admin ID is already used."
        );
      }
      let createdUid: string | null = null;
      try {
        const authUser = await auth.createUser({
          email,
          password,
          displayName: fullName,
          disabled: false,
        });
        createdUid = authUser.uid;
        await auth.setCustomUserClaims(authUser.uid, {
          role: "admin",
          accountId: adminId,
        });
        const batch = db.batch();
        batch.create(db.collection("users").doc(authUser.uid), {
          uid: authUser.uid,
          accountId: adminId,
          role: "admin",
          displayName: fullName,
          recoveryEmail: email,
          isActive: true,
          createdAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        });
        batch.create(db.collection("admins").doc(authUser.uid), {
          uid: authUser.uid,
          adminId,
          fullName,
          position,
          email,
          role: "admin",
          isActive: true,
          createdBy: caller.uid,
          createdAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        });
        batch.create(mappingReference, {
          uid: authUser.uid,
          adminId,
          createdAt: FieldValue.serverTimestamp(),
        });
        batch.create(db.collection("audit_logs").doc(), {
          action: `Added administrator ${fullName} (${adminId}) ` +
          `with position ${position}.`,
          actionType: "administratorCreated",
          performedByName: actorProfile.get("fullName") || caller.uid,
          performedByAdminId: actorProfile.get("adminId") || "",
          targetUid: authUser.uid,
          targetAdminId: adminId,
          performedBy: caller.uid,
          createdAt: FieldValue.serverTimestamp(),
        });
        await batch.commit();
        return {
          success: true,
          uid: authUser.uid,
          adminId,
        };
      } catch (error) {
        if (createdUid) {
          try {
            await auth.deleteUser(createdUid);
          } catch (cleanupError) {
            console.error("Admin creation rollback failed.", {
              uid: createdUid,
              code: (cleanupError as {code?: string}).code ?? "UNKNOWN",
            });
          }
        }
        if (error instanceof HttpsError) {
          throw error;
        }
        const code = (error as {code?: string | number}).code;
        if (code === "auth/email-already-exists") {
          throw new HttpsError(
            "already-exists",
            "That email address is already registered."
          );
        }
        if (code === 6 || code === "already-exists") {
          throw new HttpsError(
            "already-exists",
            "That Admin ID or administrator record is already used."
          );
        }
        if (code === "auth/invalid-email") {
          throw new HttpsError(
            "invalid-argument",
            "Firebase Authentication rejected this email address."
          );
        }
        if (code === "auth/invalid-password") {
          throw new HttpsError(
            "invalid-argument",
            "The password does not meet authentication requirements."
          );
        }
        console.error("Creating administrator failed.", {
          adminId,
          code: code ?? "UNKNOWN",
        });
        throw new HttpsError(
          "internal",
          "The administrator account could not be created."
        );
      }
    });
  }
);
/**
 * Deletes only Firebase Authentication after app-side cleanup.
 * Authorization uses a fixed read; this callable never mutates Firestore.
 */
export const deleteAdminAccount = onCall(
  {
    region: "asia-southeast1", timeoutSeconds: 60, memory: "256MiB",
    cpu: "gcf_gen1", concurrency: 1, minInstances: 0, maxInstances: 2,
  },
  async (request) => {
    await assertMaintenanceAvailable();
    if (!request.auth) {
      throw new HttpsError("unauthenticated", "Login required.");
    }
    const input = request.data as DeleteAdminData | undefined;
    const uid = requiredText(input?.uid, "Administrator UID");
    const adminId = requiredText(input?.adminId, "Admin ID").toUpperCase();
    const auditId = requiredText(input?.deletionAuditId, "Deletion operation");
    if (uid === request.auth.uid || uid.includes("/") ||
        auditId.includes("/") || !/^[A-Z0-9-]{3,30}$/.test(adminId)) {
      throw new HttpsError("permission-denied", "Invalid deletion target.");
    }
    const db = getFirestore();
    const [caller, user, profile, audit] = await db.getAll(
      db.collection("users").doc(request.auth.uid),
      db.collection("users").doc(uid),
      db.collection("admins").doc(uid),
      db.collection("audit_logs").doc(auditId),
    );
    if (caller.get("role") !== "superAdmin" ||
        caller.get("isActive") !== true) {
      throw new HttpsError("permission-denied",
        "Active super admin required.");
    }
    if (user.get("role") !== "admin" || profile.get("role") !== "admin" ||
        user.get("accountId") !== adminId ||
        profile.get("adminId") !== adminId ||
        user.get("isActive") !== false || profile.get("isActive") !== false ||
        profile.get("deletionStatus") !== "deleting" ||
        profile.get("deletionAuditId") !== auditId ||
        audit.get("actionType") !== "administratorDeleted" ||
        audit.get("targetUid") !== uid ||
        audit.get("targetAdminId") !== adminId ||
        audit.get("dataCleaned") !== true) {
      throw new HttpsError("failed-precondition",
        "Finish the app's data cleanup before deleting Authentication.");
    }
    try {
      const target = await getAuth().getUser(uid);
      if (target.customClaims?.role === "superAdmin") {
        throw new HttpsError("permission-denied",
          "Cannot delete a super admin.");
      }
      await getAuth().deleteUser(uid);
    } catch (error) {
      if ((error as {code?: string}).code === "auth/user-not-found") {
        return {success: true, uid, alreadyDeleted: true};
      }
      if (error instanceof HttpsError) throw error;
      console.error("Admin Authentication deletion failed", {uid, error});
      throw new HttpsError("internal", "Auth deletion failed. Retry cleanup.");
    }
    return {success: true, uid, adminId};
  },
);
