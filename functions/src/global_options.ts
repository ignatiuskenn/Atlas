import {setGlobalOptions} from "firebase-functions/v2";

// Bound per-function scale-out while retaining the SDK's default concurrency.
setGlobalOptions({maxInstances: 5});
