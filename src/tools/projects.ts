import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { config } from "../config.js";
import { approveProject, answerStep, changeStep, continueProject, describeProject, findProject, listProjects, planProject, stopProject } from "../projects.js";

/** Genesis's side of projects: plan a goal for the crew, say how projects are going, approve a plan once it's read back. */

const text = (t: string) => ({ content: [{ type: "text" as const, text: t }] });

export const planProjectTool = tool(
  "plan_project",
  `Plan a bigger goal for ${config.owner}'s crew (e.g. "make a fitness app: logo, UI and a backend skeleton", "research X and write ` +
    `a spec"): who does what, in which order, and what each delivers. Takes about half a minute. It only makes a draft: nothing ` +
    `runs until ${config.owner} approves it (on the dashboard's Projects page, where they can also edit it, or by voice with ` +
    `approve_project). Tell them the plan in a few words: the steps and who's new.`,
  { goal: z.string().min(5).describe("The goal in the owner's words, with any detail they gave") },
  async ({ goal }) => {
    const p = await planProject(goal);
    if (p.status === "failed") return text(p.error ?? "Couldn't plan it.");
    return text(`Draft plan (not started; it's on the Projects page to approve or edit):\n${describeProject(p)}`);
  },
);

export const projectsTool = tool(
  "projects",
  `How ${config.owner}'s crew projects are going: each step's status, hand-offs, and any question a member is waiting on. ` +
    `Without a project name, the latest few.`,
  { project: z.string().optional().describe("Part of the project's title") },
  async ({ project }) => {
    if (project) {
      const p = findProject(project);
      return text(p ? describeProject(p) : "No project by that name.");
    }
    const all = listProjects().slice(0, 4);
    return text(all.length ? all.map(describeProject).join("\n\n") : "No projects yet.");
  },
);

export const approveProjectTool = tool(
  "approve_project",
  `Start a drafted project, exactly as planned (any new crew members are added, its folder is made, and the first member ` +
    `starts). Only after reading the plan back and a clear yes from ${config.owner} in this conversation. Edits are made on the ` +
    `Projects page.`,
  { project: z.string().optional().describe("Part of the project's title; the latest draft if left out") },
  async ({ project }) => {
    const p = project ? findProject(project) : listProjects().find((x) => x.status === "draft");
    if (!p) return text("There's no draft plan to approve.");
    const r = approveProject(p.id);
    return text(typeof r === "string" ? r : `Started “${r.title}”. Folder: ${r.folder}. ${r.steps[0].memberName} goes first.`);
  },
);

export const answerProjectTool = tool(
  "answer_project_question",
  `Pass ${config.owner}'s answer to a crew member who stopped a project step to ask something (see projects).`,
  { project: z.string().describe("Part of the project's title"), answer: z.string().min(1) },
  async ({ project, answer }) => {
    const p = findProject(project);
    const step = p?.steps.find((s) => s.status === "question");
    if (!p || !step) return text("No question is waiting in that project.");
    return text(answerStep(p.id, step.id, answer));
  },
);

export const continueProjectTool = tool(
  "continue_project",
  `A crew member handed off its part of a project and it's waiting for ${config.owner}'s OK (see projects). With no change, ` +
    `the next member starts. With a change ("make the logo green"), the same member does its part again with that change. ` +
    `Also for a step that didn't finish (failed, e.g. a network error): with no change it's tried again ("try again", ` +
    `"restart it", "retry the scriptwriter"). Only when ${config.owner} says so.`,
  { project: z.string().describe("Part of the project's title"), change: z.string().optional().describe("What to change, in their words") },
  async ({ project, change }) => {
    const p = findProject(project);
    if (!p) return text("No project by that name.");
    return text(change?.trim() ? changeStep(p.id, change) : continueProject(p.id));
  },
);

export const stopProjectTool = tool(
  "stop_project",
  `Stop one of ${config.owner}'s crew projects: the member at work finishes, nothing after starts.`,
  { project: z.string().describe("Part of the project's title") },
  async ({ project }) => {
    const p = findProject(project);
    return text(p ? stopProject(p.id) : "No project by that name.");
  },
);

export const projectTools = [planProjectTool, projectsTool, approveProjectTool, answerProjectTool, continueProjectTool, stopProjectTool];
