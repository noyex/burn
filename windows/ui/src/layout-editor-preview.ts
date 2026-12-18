import { mount } from "svelte";
import "./lib/theme.css";
import LayoutEditorPreviewApp from "./lib/layoutEditor/components/LayoutEditorPreviewApp.svelte";

export default mount(LayoutEditorPreviewApp, { target: document.getElementById("preview-root")! });
