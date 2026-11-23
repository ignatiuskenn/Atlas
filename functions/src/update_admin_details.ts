import {
  assertMaintenanceAvailable, withMaintenanceWrite,
} from "./maintenance_access";
import "./global_options";
/* eslint-disable valid-jsdoc, require-jsdoc */
import {getAuth} from "firebase-admin/auth";
import {FieldValue, getFirestore} from "firebase-admin/firestore";
import {HttpsError, onCall} from "firebase-functions/v2/https";

function requiredText(value: unknown, label: string): string {
  if (typeof value !== "string" || !value.trim()) {
    throw new HttpsError("invalid-argument", `${label} is required.`);
  }
  return value.trim();
}

export const updateAdminDetails = onCall(
  {
    region: "asia-southeast1",
    timeoutSeconds: 120,
    memory: "256MiB",
    maxInstances: 5,
  },
  async (request) => {
    return withMaintenanceWrite(request.auth?.uid, async () => {
      await assertMaintenanceAvailable();
      if (!request.auth) {
        throw new HttpsError("unauthenticated", "You must be logged in.");
      }
      const input = request.data as Record<string, unknown> | undefined;
      const uid = requiredText(input?.uid, "Administrator UID");
      const fullName = requiredText(input?.fullName, "Full name");
      const position = requiredText(input?.position, "Position");
      const email = requiredText(input?.email, "Email").toLowerCase();
      if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) {
        throw new HttpsError("invalid-argument", "Enter a valid email.");
      }
      if (fullName.length > 150 || position.length > 150) {
        throw new HttpsError("invalid-argument", "A field is too long.");
      }
      const db = getFirestore();
      const auth = getAuth();
      const callerRef = db.collection("users").doc(request.auth.uid);
      const adminRef = db.collection("admins").doc(uid);
      const userRef = db.collection("users").doc(uid);
      const [caller, admin, user] = await db.getAll(
        callerRef, adminRef, userRef
      );
      if (caller.get("role") !== "superAdmin" ||
        caller.get("isActive") !== true) {
        throw new HttpsError(
          "permission-denied", "Only the super administrator can edit admins."
        );
      }
      const role = admin.get("role");
      if (!admin.exists || !user.exists ||
        (role !== "admin" && role !== "superAdmin") ||
        user.get("role") !== role) {
        throw new HttpsError("not-found", "The administrator was not found.");
      }
      const previous = admin.data()!;
      const authUser = await auth.getUser(uid);
      const changes: string[] = [];
      for (const [key, next] of Object.entries({fullName, position, email})) {
        const old = String(previous[key] ?? "");
        if (old !== next) {
          changes.push(`${key}: ${JSON.stringify(old)} to ` +
          JSON.stringify(next));
        }
      }
      if (!changes.length) {
        return {success: true, uid, changed: false};
      }
      let authChanged = false;
      let committed = false;
      try {
        const emailChanged = authUser.email?.toLowerCase() !== email;
        await auth.updateUser(uid, {
          displayName: fullName,
          email,
          ...(emailChanged ? {emailVerified: false} : {}),
        });
        authChanged = true;
        const batch = db.batch();
        batch.update(adminRef, {
          fullName, position, email,
          updatedBy: request.auth.uid,
          updatedAt: FieldValue.serverTimestamp(),
        });
        batch.update(userRef, {
          displayName: fullName,
          recoveryEmail: email,
          updatedAt: FieldValue.serverTimestamp(),
        });
        batch.create(db.collection("audit_logs").doc(), {
          action: `Edited administrator ${fullName} ` +
          `(${previous.adminId ?? uid}): ${changes.join("; ")}`,
          actionType: "administratorUpdated",
          performedBy: request.auth.uid,
          performedByName: String(caller.get("displayName") ?? "Administrator"),
          targetUid: uid,
          targetAdminId: previous.adminId ?? "",
          before: {
            fullName: previous.fullName ?? "",
            position: previous.position ?? "",
            email: previous.email ?? "",
          },
          after: {fullName, position, email},
          status: "Recorded",
          createdAt: FieldValue.serverTimestamp(),
        });
        await batch.commit();
        committed = true;
        return {success: true, uid, changed: true};
      } catch (error) {
        if (authChanged && !committed) {
          try {
            await auth.updateUser(uid, {
              displayName: authUser.displayName ?? "",
              email: authUser.email,
              emailVerified: authUser.emailVerified,
            });
          } catch (rollbackError) {
            console.error("Admin Auth rollback failed.", {uid, rollbackError});
          }
        }
        const code = (error as {code?: string}).code;
        if (code === "auth/email-already-exists") {
          throw new HttpsError(
            "already-exists", "That email is already registered."
          );
        }
        if (code === "auth/invalid-email") {
          throw new HttpsError("invalid-argument", "Enter a valid email.");
        }
        console.error("Updating administrator failed.", {uid, error});
        throw new HttpsError(
          "internal", "Administrator details could not be updated."
        );
      }
    });
  }
);
