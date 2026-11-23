/* eslint-disable valid-jsdoc, require-jsdoc, max-len */
import {FieldPath, getFirestore, Timestamp} from "firebase-admin/firestore";

export const MAX_STUDENTS = 500;
export const MAX_EVENTS = 50;
export const MAX_ATTENDANCE = 20000;
type Row = Record<string, unknown>;
export interface AnalyticsDataPlan {
  sources: Array<"students" | "events" | "attendance">;
  studentIds: string[];
  studentNames: string[];
  yearLevels: number[];
  sections: string[];
  eventIds: string[];
  eventNames: string[];
  eventStatuses: string[];
  attendanceStatuses: string[];
  fromDate: string;
  toDate: string;
  maxRecords: number;
  groupBy: string[];
  metrics: string[];
  detailRecords: boolean;
  resultLimit: number;
  sortBy: string;
  descending: boolean;
}
export interface AnalyticsDataset {
  students: Row[];
  events: Row[];
  attendance: Row[];
  truncated: boolean;
  notes: string[];
  scannedAttendance: number;
  duplicatesExcluded: number;
}
const STATUSES = ["absent", "present", "inOnly", "outOnly", "excused"];
const STUDENT_BASE = ["studentId", "firstName", "middleName", "lastName", "yearLevel", "section", "registrationStatus"];
const COUNTERS = [...STATUSES, "servicingPoints"];
const EVENT_BASE = ["eventCode", "eventName", "name", "title", "status", "date", "startTime", "eventStartedAt", "noSignOut"];
const ATTENDANCE_BASE = ["studentId", "attendanceStatus", "appliedStatus", "updatedAt"];
const normalized = (value: unknown): string => String(value ?? "").trim().toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "");
const number = (value: unknown): number => typeof value === "number" && Number.isFinite(value) ? value : 0;
function iso(value: unknown): unknown {
  if (value instanceof Timestamp) return value.toDate().toISOString();
  if (value instanceof Date) return value.toISOString();
  return typeof value === "string" ? value.slice(0, 300) : value;
}
function projected(doc: FirebaseFirestore.QueryDocumentSnapshot | FirebaseFirestore.DocumentSnapshot): Row {
  const row: Row = {id: doc.id};
  for (const [key, value] of Object.entries(doc.data() ?? {})) row[key] = iso(value);
  return row;
}
function statusOf(value: unknown): string {
  return STATUSES.find((status) => normalized(status) === normalized(value)) ?? "unknown";
}
function dateOf(event: Row): string {
  return String(event.eventStartedAt ?? event.date ?? event.startTime ?? "");
}
function matchesDate(event: Row, plan: AnalyticsDataPlan): boolean {
  if (!plan.fromDate && !plan.toDate) return true;
  const value = Date.parse(dateOf(event));
  return Number.isFinite(value) && (!plan.fromDate || value >= Date.parse(plan.fromDate)) && (!plan.toDate || value <= Date.parse(plan.toDate));
}
function nameOf(student: Row): string {
  return [student.firstName, student.middleName, student.lastName].filter(Boolean).join(" ");
}
function nameMatches(name: string, requested: string[]): boolean {
  return !requested.length || requested.some((item) => normalized(item).split(/\s+/).every((part) => normalized(name).includes(part)));
}

/** Read projections only: never fetch embeddings, email, passwords or files. */
export async function executeAnalyticsPlan(plan: AnalyticsDataPlan, db = getFirestore()): Promise<AnalyticsDataset> {
  const data: AnalyticsDataset = {students: [], events: [], attendance: [], truncated: false, notes: [], scannedAttendance: 0, duplicatesExcluded: 0};
  const attendanceNeeded = plan.sources.includes("attendance");
  const profilesNeeded = plan.sources.includes("students") || plan.studentNames.length > 0 || plan.yearLevels.length > 0 || plan.sections.length > 0 || plan.groupBy.some((g) => ["student", "yearLevel", "section"].includes(g));
  const eventsNeeded = attendanceNeeded || plan.sources.includes("events");
  const studentFields = [...STUDENT_BASE];
  if (!attendanceNeeded) studentFields.push(...STATUSES, ...(plan.metrics.includes("points") ? ["servicingPoints"] : []));
  if (plan.metrics.includes("profiles")) studentFields.push("program", "accountStatus", "createdAt");
  const eventFields = [...EVENT_BASE];
  // Event counters are closure snapshots; current totals come from attendance.
  if (plan.metrics.includes("points")) eventFields.push("pointsPerSignature");
  if (plan.metrics.includes("timing") || plan.detailRecords) eventFields.push("signInCutoff", "outStart", "eventClosedAt");
  if (plan.metrics.includes("profiles")) eventFields.push("locationName", "description", "radiusMeters");
  const readStudents = async (): Promise<void> => {
    if (!profilesNeeded) return;
    let query: FirebaseFirestore.Query = db.collection("students");
    if (plan.studentIds.length) query = query.where("studentId", "in", plan.studentIds.slice(0, 30));
    const snapshot = await query.select(...studentFields).orderBy(FieldPath.documentId()).limit(MAX_STUDENTS + 1).get();
    data.truncated ||= snapshot.size > MAX_STUDENTS;
    data.students = snapshot.docs.slice(0, MAX_STUDENTS).map(projected).filter((student) => {
      const id = String(student.studentId ?? "").toUpperCase();
      return (!plan.studentIds.length || plan.studentIds.includes(id)) && nameMatches(nameOf(student), plan.studentNames) && (!plan.yearLevels.length || plan.yearLevels.includes(Number(student.yearLevel))) && (!plan.sections.length || plan.sections.some((s) => normalized(s) === normalized(student.section)));
    });
  };
  const readEvents = async (): Promise<void> => {
    if (!eventsNeeded) return;
    let docs: FirebaseFirestore.DocumentSnapshot[];
    if (plan.eventIds.length) {
      // Resolve public codes once; attendance paths always use internal IDs.
      const ids = await Promise.all(plan.eventIds.slice(0, MAX_EVENTS).map(async (id) => {
        if (!/^EVT-\d+$/i.test(id)) return id;
        const mapping = await db.collection("event_codes").doc(id.toUpperCase()).get();
        const internal = mapping.get("eventId");
        if (typeof internal !== "string") data.notes.push(`Event ID ${id} was not found.`);
        return typeof internal === "string" ? internal : "";
      }));
      const unique = [...new Set(ids.filter(Boolean))];
      docs = unique.length ? await db.getAll(...unique.map((id) => db.collection("events").doc(id)), {fieldMask: eventFields}) : [];
    } else {
      let query: FirebaseFirestore.Query = db.collection("events");
      if (plan.eventStatuses.length) query = query.where("status", "in", plan.eventStatuses);
      const snapshot = await query.select(...eventFields).orderBy(FieldPath.documentId()).limit(MAX_EVENTS + 1).get();
      data.truncated ||= snapshot.size > MAX_EVENTS;
      docs = snapshot.docs.slice(0, MAX_EVENTS);
    }
    data.events = docs.filter((doc) => doc.exists).map(projected).filter((event) => event.status !== "deleting" && nameMatches(String(event.eventName ?? event.name ?? event.title ?? ""), plan.eventNames) && (!plan.eventStatuses.length || plan.eventStatuses.some((s) => normalized(s) === normalized(event.status))) && matchesDate(event, plan));
  };
  await Promise.all([readStudents(), readEvents()]);
  if (!attendanceNeeded) return data;
  const studentFilter = plan.studentNames.length > 0 || plan.yearLevels.length > 0 || plan.sections.length > 0;
  const studentIds = studentFilter ? data.students.map((s) => String(s.studentId).toUpperCase()) : plan.studentIds;
  if (studentFilter && !studentIds.length) {
    data.notes.push("No student profiles matched the requested filters.");
    return data;
  }
  const selectedStudents = new Set(studentIds);
  const fields = [...ATTENDANCE_BASE];
  if (plan.metrics.includes("points")) fields.push("servicePoints", "appliedServicePoints");
  if (plan.metrics.includes("timing") || plan.detailRecords) fields.push("timeIn", "timeOut", "timeout");
  const maximum = Math.min(MAX_ATTENDANCE, plan.maxRecords);
  const canonical = new Map<string, Row>();
  let stopped = false;
  for (let eventIndex = 0; eventIndex < data.events.length; eventIndex++) {
    const event = data.events[eventIndex];
    let query: FirebaseFirestore.Query = db.collection("events").doc(String(event.id)).collection("attendance");
    if (studentIds.length > 0 && studentIds.length <= 30) query = query.where("studentId", "in", studentIds);

    query = query.select(...fields).orderBy(FieldPath.documentId());
    let cursor: FirebaseFirestore.QueryDocumentSnapshot | undefined;
    for (;;) {
      const remaining = maximum - data.scannedAttendance;
      if (remaining <= 0) {
        // One probe distinguishes an exact 20,000 result from a clipped scan.
        const probe = await (cursor ? query.startAfter(cursor) : query).limit(1).get();
        data.truncated ||= !probe.empty || eventIndex + 1 < data.events.length;
        stopped = true;
        break;
      }
      const pageSize = Math.min(500, remaining);
      const snapshot = await (cursor ? query.startAfter(cursor) : query).limit(pageSize).get();
      data.scannedAttendance += snapshot.size;
      for (const doc of snapshot.docs) {
        const row = projected(doc);
        const sid = String(row.studentId ?? "").toUpperCase();
        if (!sid || (selectedStudents.size && !selectedStudents.has(sid))) continue;
        const status = statusOf(row.attendanceStatus ?? row.appliedStatus);
        // Keep all statuses for the chosen student/event scope until aggregation;
        // the displayed filtered totals are computed without false denominators.
        row.studentId = sid;
        row.eventId = event.id;
        row.attendanceStatus = status;
        const key = `${event.id}/${sid}`;
        const prior = canonical.get(key);
        if (prior) data.duplicatesExcluded++;
        if (!prior || doc.id === sid || (prior.id !== sid && String(row.updatedAt ?? "") > String(prior.updatedAt ?? ""))) canonical.set(key, row);
      }
      cursor = snapshot.docs[snapshot.docs.length - 1];
      if (snapshot.size < pageSize) break;
    }
    if (stopped) break;
  }
  data.attendance = [...canonical.values()];
  if (data.duplicatesExcluded) data.notes.push(`${data.duplicatesExcluded} duplicate event/student attendance documents were excluded; Student-ID document takes precedence.`);
  if (data.truncated) data.notes.push("A configured read limit was reached. Totals cover only the processed scope; narrow the question for a complete result.");
  return data;
}

interface Totals {
  records: number; absent: number; present: number; inOnly: number; outOnly: number; excused: number; unknown: number;
  servicePoints?: number;
  timedRecords?: number; recordedDurationMinutes?: number;
}
function emptyTotals(plan: AnalyticsDataPlan): Totals {
  return {records: 0, absent: 0, present: 0, inOnly: 0, outOnly: 0, excused: 0, unknown: 0, ...(plan.metrics.includes("points") ? {servicePoints: 0} : {}), ...(plan.metrics.includes("timing") ? {timedRecords: 0, recordedDurationMinutes: 0} : {})};
}
function add(totals: Totals, row: Row): void {
  totals.records++;
  const status = statusOf(row.attendanceStatus) as keyof Pick<Totals, "absent" | "present" | "inOnly" | "outOnly" | "excused" | "unknown">;
  totals[status]++;
  if (totals.servicePoints !== undefined) totals.servicePoints += number(row.servicePoints ?? row.appliedServicePoints);
  if (totals.timedRecords !== undefined) {
    const minutes = (Date.parse(String(row.timeOut ?? row.timeout)) - Date.parse(String(row.timeIn))) / 60000;
    if (Number.isFinite(minutes) && minutes >= 0) {
      totals.timedRecords++; totals.recordedDurationMinutes! += minutes;
    }
  }
}
function finalized(totals: Totals, scope = totals): Row {
  return {...totals, rateDenominatorRecords: scope.records, presentRatePercent: scope.records ? Math.round(scope.present / scope.records * 10000) / 100 : 0, absenceRatePercent: scope.records ? Math.round(scope.absent / scope.records * 10000) / 100 : 0};
}

function distribution(rows: Row[], field: string): Record<string, number> {
  const counts: Record<string, number> = {};
  for (const row of rows) {
    const key = String(row[field] ?? "Unknown");
    counts[key] = (counts[key] ?? 0) + 1;
  }
  return counts;
}

/** Deterministic arithmetic on every processed record, never on a sample. */
export function buildAnalyticsContext(plan: AnalyticsDataPlan, data: AnalyticsDataset): Row {
  const students = new Map(data.students.map((s) => [String(s.studentId).toUpperCase(), s]));
  const events = new Map(data.events.map((e) => [String(e.id), e]));
  const totals = emptyTotals(plan); const scopeTotals = emptyTotals(plan);
  const groups = new Map<string, Map<string, {identity: Row; totals: Totals; scope: Totals}>>();
  for (const grouping of plan.groupBy.filter((g) => g !== "status")) groups.set(grouping, new Map());
  const details: Row[] = [];
  let matchedRecords = 0;
  const statusFilter = new Set(plan.attendanceStatuses.map(statusOf));
  for (const row of data.attendance) {
    add(scopeTotals, row);
    const matched = !statusFilter.size || statusFilter.has(String(row.attendanceStatus));
    if (matched) {
      matchedRecords++; add(totals, row);
    }
    const student = students.get(String(row.studentId)) ?? {}; const event = events.get(String(row.eventId)) ?? {};
    for (const [grouping, buckets] of groups) {
      let key: string; let identity: Row;
      if (grouping === "student") {
        key = String(row.studentId); identity = {studentId: key, ...(nameOf(student) ? {name: nameOf(student)} : {}), yearLevel: student.yearLevel ?? "Unknown", section: student.section ?? "Unknown"};
      } else if (grouping === "event") {
        key = String(row.eventId); identity = {eventId: key, eventCode: event.eventCode ?? "", eventName: event.eventName ?? event.name ?? event.title ?? "", date: dateOf(event)};
      } else if (grouping === "yearLevel" || grouping === "section") {
        key = String(student[grouping] ?? "Unknown"); identity = {[grouping]: key};
      } else {
        const timestamp = Date.parse(dateOf(event)); const day = Number.isFinite(timestamp) ? new Date(timestamp + 8 * 3600000).toISOString().slice(0, 10) : "Unknown"; key = grouping === "month" ? day.slice(0, 7) : day; identity = {[grouping]: key};
      }
      let bucket = buckets.get(key);
      if (!bucket) {
        bucket = {identity, totals: emptyTotals(plan), scope: emptyTotals(plan)}; buckets.set(key, bucket);
      }
      add(bucket.scope, row);
      if (matched) add(bucket.totals, row);
    }
    if (matched && plan.detailRecords) details.push({studentId: row.studentId, ...(nameOf(student) ? {name: nameOf(student)} : {}), eventCode: event.eventCode ?? row.eventId, eventName: event.eventName ?? "", date: dateOf(event), status: row.attendanceStatus, ...(plan.metrics.includes("points") ? {servicePoints: number(row.servicePoints ?? row.appliedServicePoints)} : {}), ...(plan.metrics.includes("timing") ? {timeIn: row.timeIn ?? null, timeOut: row.timeOut ?? row.timeout ?? null} : {})});
  }
  const sort = (a: Row, b: Row): number => {
    const x = a[plan.sortBy] ?? (plan.sortBy === "servicePoints" ? a.servicingPoints : undefined); const y = b[plan.sortBy] ?? (plan.sortBy === "servicePoints" ? b.servicingPoints : undefined);
    const order = typeof x === "number" && typeof y === "number" ? x - y : String(x ?? "").localeCompare(String(y ?? ""));
    return (plan.descending ? -1 : 1) * order || String(a.studentId ?? a.eventId ?? "").localeCompare(String(b.studentId ?? b.eventId ?? ""));
  };
  let limit = plan.resultLimit;
  let context: Row;
  do {
    const grouped: Row = {};
    for (const [key, buckets] of groups) {
      const rows = [...buckets.values()].filter((bucket) => !statusFilter.size || bucket.totals.records > 0).map((b) => ({...b.identity, ...finalized(b.totals, b.scope)})).sort(sort);
      grouped[key] = {totalGroups: rows.length, shown: Math.min(limit, rows.length), rows: rows.slice(0, limit)};
    }
    context = {
      scope: {timezone: "Asia/Manila", eventDateFilter: {from: plan.fromDate, to: plan.toDate}, requestedStudentIds: plan.studentIds, requestedStudentNames: plan.studentNames, requestedEventIds: plan.eventIds, requestedEventNames: plan.eventNames, attendanceStatusFilter: plan.attendanceStatuses, processedStudentProfiles: data.students.length, processedEvents: data.events.length, processedUniqueAttendance: data.attendance.length, scannedAttendance: data.scannedAttendance, matchedAttendance: matchedRecords, truncated: data.truncated, notes: data.notes},
      definitions: {rates: "Rates use all statuses in the selected event/student scope before the attendanceStatusFilter. Excused is included. Each rateDenominatorRecords states the denominator; group rates use all scoped records in that group.", noMissingRecordsInvented: "A missing attendance document is not assumed absent.", points: "Only saved service points are summed; one service point is one minute."},
      totals: finalized(totals, scopeTotals), scopeTotalsBeforeStatusFilter: finalized(scopeTotals), groups: grouped,
      ...(plan.detailRecords ? {details: {matching: matchedRecords, shown: Math.min(limit, details.length), rows: details.sort(sort).slice(0, limit)}} : {}),
      ...(!plan.sources.includes("attendance") ? {studentProfiles: {matching: data.students.length, rows: [...data.students].sort(sort).slice(0, limit)}, eventRecords: {matching: data.events.length, rows: [...data.events].sort(sort).slice(0, limit)}, profileSummary: {byRegistrationStatus: distribution(data.students, "registrationStatus"), students: data.students.length, eventCount: data.events.length, eventStatusCounts: distribution(data.events, "status"), byYearLevel: distribution(data.students, "yearLevel"), bySection: distribution(data.students, "section"), ...(plan.metrics.includes("profiles") ? {byAccountStatus: distribution(data.students, "accountStatus"), byProgram: distribution(data.students, "program")} : {}), studentSavedCounters: Object.fromEntries(COUNTERS.filter((key) => key !== "servicingPoints" || plan.metrics.includes("points")).map((key) => [key, data.students.reduce((sum, student) => sum + number(student[key]), 0)]))}} : {}),
      outputLimit: {rowsPerGroupOrDetails: limit, note: "Totals use all processed matching records; displayed rows can be shorter. Do not claim omitted individual rows were supplied."},
    };
    if (JSON.stringify(context).length <= 65000 || limit <= 1) break;
    limit = Math.max(1, Math.floor(limit / 2));
  } while (limit > 0);
  return context;
}
