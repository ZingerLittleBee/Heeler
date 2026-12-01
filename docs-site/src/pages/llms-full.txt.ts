import type { APIRoute } from 'astro';
import { llmsFull, plainText } from '@/lib/llms.ts';

export const GET: APIRoute = ({ site }) => plainText(llmsFull('en', site));
