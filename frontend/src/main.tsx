import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import "./index.css";
import { App } from "./App";
import { HintProvider } from "@/fog-ui/fog/hint";
import { applyStoredTheme } from "./hooks/useTheme";

applyStoredTheme();

createRoot(document.getElementById("root")!).render(
  <StrictMode>
    <HintProvider>
      <App />
    </HintProvider>
  </StrictMode>,
);
