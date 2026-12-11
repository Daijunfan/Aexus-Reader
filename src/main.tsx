import React from "react";
import ReactDOM from "react-dom/client";
import { flushSync } from "react-dom";
import { useAexusStore } from "./store/useAexusStore";
import "./styles/tokens.css";
import { App } from "./App";

// Load the library snapshot while native listener registration is in flight.
void useAexusStore.getState().bootstrap();
flushSync(() => ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    <App />
  </React.StrictMode>
));
