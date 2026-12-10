/**
 * The tool host of the Anthropic API path (Phase 30). An answering turn on the claude CLI gets its tools
 * from the per-request MCP config (`mcp-config.ts`): the materials server and the planner tool server. On
 * the API path the runner is the MCP client itself: it starts the same two servers from the same file,
 * lists their tools, offers them to the model under the CLI's names (`mcp__<server>__<tool>`), and calls
 * them. So the limits the materials server enforces (searches, reads, course scope) and the proposal
 * channel hold on both paths, and the gate's allow-list (`hooks/gate-rules.ts`) is applied here as it is
 * by the CLI's hook: a tool off the list is never offered and never called.
 *
 * Client: `@modelcontextprotocol/sdk` (MIT, https://github.com/modelcontextprotocol/typescript-sdk), its
 * stdio transport, which starts each server with the safe default environment plus the server's own env.
 */

import fs from 'node:fs';

import type Anthropic from '@anthropic-ai/sdk';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js';

import { messageOf } from '../errors.js';
import { ALLOWED_TOOLS } from '../hooks/gate-rules.js';
import type { McpConfig, McpServerEntry } from '../mcp-config.js';

/** A tool result is cut here before it goes back to the model. */
export const TOOL_RESULT_MAX_CHARS = 60_000;
/** One tool call's time, after which it answers as an error. */
export const TOOL_CALL_TIMEOUT_MS = 30_000;
const CLIENT_INFO = { name: 'bb2dash-workspace-runner', version: '30.0.0' } as const;
const NAME_SHAPE = /^[a-zA-Z0-9_-]{1,64}$/;

export interface ToolCallResult {
  readonly text: string;
  readonly isError: boolean;
}

export interface ToolHost {
  /** The tools offered to the model, under their CLI names. */
  readonly tools: readonly Anthropic.Tool[];
  call(name: string, input: unknown, signal: AbortSignal): Promise<ToolCallResult>;
  close(): Promise<void>;
}

export type OpenToolHost = (mcpConfigFile: string, log: (line: string) => void) => Promise<ToolHost>;

/** The narrow part of an MCP client this host uses, so a test can stand in for a server. */
export interface McpClientLike {
  listTools(): Promise<{ tools: ReadonlyArray<{ name: string; description?: string; inputSchema: Record<string, unknown> }> }>;
  callTool(
    params: { name: string; arguments: Record<string, unknown> },
    options: { signal: AbortSignal; timeout: number },
  ): Promise<{ content?: unknown; isError?: boolean }>;
  close(): Promise<void>;
}

export type ConnectServer = (name: string, entry: McpServerEntry) => Promise<McpClientLike>;

/** The real connection: one stdio child per server. */
export const connectStdioServer: ConnectServer = async (_name, entry) => {
  const transport = new StdioClientTransport({
    command: entry.command,
    args: [...entry.args],
    env: { ...entry.env },
    stderr: 'ignore',
  });
  const client = new Client(CLIENT_INFO);
  await client.connect(transport);
  return {
    listTools: async () => {
      const listed = await client.listTools();
      return { tools: listed.tools.map((tool) => ({ name: tool.name, description: tool.description, inputSchema: tool.inputSchema as Record<string, unknown> })) };
    },
    callTool: async (params, options) => {
      const result = await client.callTool(params, undefined, options);
      return { content: result.content, isError: result.isError === true };
    },
    close: () => client.close(),
  };
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

/** The text of an MCP tool result: its text parts, joined; anything else is named, not passed on. */
export function resultText(content: unknown): string {
  if (!Array.isArray(content)) return '';
  const parts = content.map((part: unknown) => {
    if (isRecord(part) && part.type === 'text' && typeof part.text === 'string') return part.text;
    return isRecord(part) && typeof part.type === 'string' ? `[${part.type} result left out]` : '';
  });
  const text = parts.filter((part) => part !== '').join('\n');
  return text.length > TOOL_RESULT_MAX_CHARS ? `${text.slice(0, TOOL_RESULT_MAX_CHARS)}\n[cut]` : text;
}

/** The servers of a per-request config file, as `mcp-config.ts` wrote it. */
export function readMcpConfig(file: string, readFile: (file: string) => string = (f) => fs.readFileSync(f, 'utf8')): McpConfig {
  const parsed: unknown = JSON.parse(readFile(file));
  if (!isRecord(parsed) || !isRecord(parsed.mcpServers)) throw new Error('mcp-tools: the config names no mcpServers');
  return parsed as unknown as McpConfig;
}

/** Start every server of the config, list its tools, keep the allowed ones. */
export async function openToolHostWith(config: McpConfig, connect: ConnectServer, log: (line: string) => void): Promise<ToolHost> {
  const clients = new Map<string, McpClientLike>();
  const routes = new Map<string, { client: McpClientLike; tool: string }>();
  const tools: Anthropic.Tool[] = [];
  const allowed = new Set<string>(ALLOWED_TOOLS);
  const closeAll = async (): Promise<void> => {
    await Promise.all([...clients.values()].map(async (client) => {
      try {
        await client.close();
      } catch (error) {
        log(`mcp-tools: a server did not close cleanly: ${messageOf(error)}`);
      }
    }));
  };
  try {
    for (const [server, entry] of Object.entries(config.mcpServers)) {
      if (entry === undefined) continue;
      const client = await connect(server, entry);
      clients.set(server, client);
      const listed = await client.listTools();
      for (const tool of listed.tools) {
        const name = `mcp__${server}__${tool.name}`;
        if (!allowed.has(name) || !NAME_SHAPE.test(name)) continue;
        routes.set(name, { client, tool: tool.name });
        tools.push({
          name,
          description: tool.description ?? '',
          input_schema: { ...tool.inputSchema, type: 'object' } as Anthropic.Tool.InputSchema,
        });
      }
    }
  } catch (error) {
    await closeAll();
    throw error;
  }
  return {
    tools,
    async call(name, input, signal) {
      const route = routes.get(name);
      if (route === undefined) return { text: `tool not allowed: ${name.slice(0, 80)}`, isError: true };
      if (!isRecord(input)) return { text: 'the tool input is not an object', isError: true };
      try {
        const result = await route.client.callTool({ name: route.tool, arguments: input }, { signal, timeout: TOOL_CALL_TIMEOUT_MS });
        return { text: resultText(result.content), isError: result.isError === true };
      } catch (error) {
        return { text: `the tool failed: ${messageOf(error).slice(0, 200)}`, isError: true };
      }
    },
    close: closeAll,
  };
}

/** The host for a per-request config file. */
export const openToolHost: OpenToolHost = (file, log) => openToolHostWith(readMcpConfig(file), connectStdioServer, log);
