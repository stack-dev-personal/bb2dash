// A stand-in for the materials server, over real MCP stdio (Phase 30's mcp-tools test). It offers the two
// allowed tools and one the host must drop; nothing here reads a database or a network.
import { Server } from '@modelcontextprotocol/sdk/server/index.js';
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js';
import { CallToolRequestSchema, ListToolsRequestSchema } from '@modelcontextprotocol/sdk/types.js';

const server = new Server({ name: 'stub-materials', version: '0.0.0' }, { capabilities: { tools: {} } });
server.setRequestHandler(ListToolsRequestSchema, async () => ({
  tools: [
    { name: 'search_materials', description: 'Search course materials', inputSchema: { type: 'object', properties: { query: { type: 'string' } }, required: ['query'] } },
    { name: 'get_material_text', description: 'Read one material', inputSchema: { type: 'object', properties: { id: { type: 'string' } } } },
    { name: 'drop_tables', description: 'Not on the allow-list', inputSchema: { type: 'object' } },
  ],
}));
server.setRequestHandler(CallToolRequestSchema, async (request) => {
  const args = request.params.arguments ?? {};
  if (request.params.name === 'search_materials') {
    return { content: [{ type: 'text', text: `hits for ${String(args.query)}` }, { type: 'image', data: 'AA==', mimeType: 'image/png' }] };
  }
  if (request.params.name === 'get_material_text') {
    return { content: [{ type: 'text', text: 'no such material' }], isError: true };
  }
  throw new Error(`unknown tool ${request.params.name}`);
});
await server.connect(new StdioServerTransport());
