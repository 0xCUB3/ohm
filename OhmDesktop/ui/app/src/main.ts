import { mount } from "svelte";

import { DesignStylesheet } from "@ohm/design";

import App from "./App.svelte";
import "./styles.css";
import "./accessibility.css";

for (const [name, value] of Object.entries(DesignStylesheet.shared.variables()))
    document.documentElement.style.setProperty(name, value);

const root = document.getElementById("root");
if (root) mount(App, { target: root });
