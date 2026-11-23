import {getApps, initializeApp} from "firebase-admin/app";
if (getApps().length === 0) initializeApp();

export {loginAdminWithId} from "./admin_login_function";
export {manageAtlasTrash} from "./atlas_trash";
export {createAdminAccount} from "./admin_management_function";
export {askAiAnalytics} from "./ai_analytics_function";
export {manageAtlasMaintenance} from "./atlas_maintenance";

export {deleteStudentRosterAuth} from "./atlas_roster_update";
