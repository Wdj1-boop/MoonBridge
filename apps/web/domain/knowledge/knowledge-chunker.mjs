import { unzipSync, strFromU8 } from 'fflate';
import { parse as parseHtml } from 'node-html-parser';
import { getDocument as openPdf } from 'pdfjs-dist/legacy/build/pdf.mjs';
import { fileURLToPath } from 'node:url';
import { ApiError, assert, sha256, text } from '../../common/utils.mjs';

const decodeEntities = value => String(value).replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&amp;/g, '&').replace(/&#(\d+);/g, (_, code) => String.fromCodePoint(Number(code)));
const clean = value => decodeEntities(String(value ?? '').replace(/\r\n?/g, '\n')).replace(/[\t\u0000]/g, ' ').replace(/ {2,}/g, ' ').replace(/\n{3,}/g, '\n\n').trim();

async function pdfText(buffer) {
  const task = openPdf({ data: new Uint8Array(buffer), isEvalSupported: false, standardFontDataUrl: fileURLToPath(new URL('../../../node_modules/pdfjs-dist/standard_fonts/', import.meta.url)).replace(/\\/g, '/') + '/' });
  const document = await task.promise;
  const pages = [];
  for (let pageNumber = 1; pageNumber <= document.numPages; pageNumber++) {
    const page = await document.getPage(pageNumber); const content = await page.getTextContent();
    pages.push(content.items.map(item => item.str).join(' '));
  }
  await task.destroy();
  return pages.join('\n\n');
}

function docxText(buffer) {
  const files = unzipSync(buffer); const entry = files['word/document.xml'];
  assert(entry, 400, 'DOCUMENT_PARSE_FAILED', 'DOCX 缺少 word/document.xml');
  const xml = strFromU8(entry);
  return xml.replace(/<w:tab[^>]*>/g, '\t').replace(/<\/w:p>/g, '\n').replace(/<[^>]+>/g, '');
}

export async function parseKnowledgeDocument({ fileName, buffer }) {
  const extension = String(fileName).split('.').pop()?.toLowerCase();
  let parser; let raw;
  try {
    if (['txt', 'md', 'markdown', 'json', 'csv', 'log'].includes(extension)) { parser = 'text'; raw = buffer.toString('utf8'); }
    else if (['html', 'htm'].includes(extension)) { parser = 'html'; raw = parseHtml(buffer.toString('utf8')).removeWhitespace().textContent; }
    else if (extension === 'docx') { parser = 'docx'; raw = docxText(buffer); }
    else if (extension === 'pdf') { parser = 'pdf'; raw = await pdfText(buffer); }
    else throw new ApiError(400, 'DOCUMENT_TYPE_UNSUPPORTED', '支持 TXT、Markdown、HTML、DOCX、PDF、JSON、CSV');
  } catch (error) { if (error instanceof ApiError) throw error; throw new ApiError(400, 'DOCUMENT_PARSE_FAILED', `文档解析失败：${error.message}`); }
  const content = clean(raw);
  assert(content, 400, 'DOCUMENT_EMPTY', '文档没有可切分的文本内容');
  const blocks = content.split(/\n{2,}|\n(?=#{1,6}\s)/).map(block => block.trim()).filter(Boolean);
  return { parser, content, blocks: blocks.length ? blocks : [content] };
}

function hardSlice(value, maxChars, overlapChars) {
  const chunks = []; let offset = 0;
  while (offset < value.length) {
    let end = Math.min(value.length, offset + maxChars);
    if (end < value.length) {
      const window = value.slice(offset, end); const boundary = Math.max(window.lastIndexOf('。'), window.lastIndexOf('！'), window.lastIndexOf('？'), window.lastIndexOf('\n'));
      if (boundary >= Math.floor(maxChars * 0.55)) end = offset + boundary + 1;
    }
    const content = value.slice(offset, end).trim(); if (content) chunks.push(content);
    if (end >= value.length) break;
    offset = Math.max(end - overlapChars, offset + 1);
  }
  return chunks;
}

export function fixedChunks(blocks, options = {}) {
  const maxChars = Math.min(4000, Math.max(50, Number(options.maxChars) || 800));
  const overlapChars = Math.min(Math.floor(maxChars / 2), Math.max(0, Number(options.overlapChars) || 120));
  const output = []; let current = '';
  for (const block of blocks) {
    if (block.length > maxChars) {
      if (current) { output.push(current); current = ''; }
      output.push(...hardSlice(block, maxChars, overlapChars)); continue;
    }
    const candidate = current ? `${current}\n\n${block}` : block;
    if (candidate.length > maxChars && current) { output.push(current); current = block; }
    else current = candidate;
  }
  if (current) output.push(current);
  if (output.length > 1 && overlapChars > 0) return output.map((chunk, index) => {
    if (!index) return chunk;
    const previous = output[index - 1]; const overlap = previous.slice(-overlapChars).trim();
    return overlap && !chunk.startsWith(overlap) ? `${overlap}\n${chunk}`.slice(0, maxChars + overlapChars + 1) : chunk;
  });
  return output;
}

function sentences(blocks) {
  return blocks.flatMap(block => {
    const heading = block.match(/^(#{1,6})\s+(.+)$/); const headingPath = heading?.[2] ?? '';
    const parts = block.replace(/^#{1,6}\s+/, '').split(/(?<=[。！？!?；;])|\n+/).map(part => part.trim()).filter(Boolean);
    return parts.map(content => ({ content, headingPath }));
  });
}
const cosine = (a, b) => a.reduce((sum, value, index) => sum + value * (b[index] ?? 0), 0);

export async function semanticChunks(blocks, options = {}, embed) {
  assert(typeof embed === 'function', 400, 'EMBEDDING_REQUIRED', '语义切分需要可用的向量模型');
  const units = sentences(blocks); if (!units.length) return [];
  const vectors = [];
  for (let offset = 0; offset < units.length; offset += 16) vectors.push(...await embed(units.slice(offset, offset + 16).map(unit => unit.content)));
  const minChars = Math.max(40, Number(options.minChars) || 200); const maxChars = Math.max(minChars + 20, Number(options.maxChars) || 900);
  const threshold = Math.min(0.99, Math.max(0.1, Number(options.similarityThreshold) || 0.62));
  const groups = []; let current = [units[0]]; let length = units[0].content.length;
  for (let index = 1; index < units.length; index++) {
    const unit = units[index]; const similarity = cosine(vectors[index - 1], vectors[index]);
    const headingChanged = unit.headingPath && unit.headingPath !== current.at(-1).headingPath;
    const shouldSplit = current.length > 0 && ((length >= minChars && (similarity < threshold || headingChanged)) || length + unit.content.length > maxChars);
    if (shouldSplit) { groups.push(current); current = [unit]; length = unit.content.length; }
    else { current.push(unit); length += unit.content.length + 1; }
  }
  if (current.length) groups.push(current);
  return groups.map(group => ({ content: group.map(unit => unit.content).join('\n'), headingPath: group[0].headingPath }));
}

export async function chunkKnowledgeDocument(parsed, options = {}, embed) {
  const strategy = options.strategy === 'semantic' ? 'semantic' : 'fixed';
  const chunks = strategy === 'semantic' ? await semanticChunks(parsed.blocks, options, embed) : fixedChunks(parsed.blocks, options);
  return chunks.map((chunk, index) => {
    const value = typeof chunk === 'string' ? { content: chunk, headingPath: '' } : chunk;
    const content = text(value.content, 12000); const headingPath = text(value.headingPath, 500);
    return { ordinal: index, content, headingPath, charCount: content.length, contentHash: sha256(content) };
  }).filter(chunk => chunk.content);
}
