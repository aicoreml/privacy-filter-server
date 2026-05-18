import { pipeline, env } from 'https://esm.sh/@huggingface/transformers@3.2.0';

env.allowLocalModels = false;

// Check pipeline API
try {
  const p = await pipeline('token-classification', 'openai/privacy-filter');
  console.log('Pipeline type:', typeof p);
  console.log('Is callable:', typeof p === 'function');

  const result = await p('Hello, my name is John and my email is john@example.com');
  console.log('Result:', JSON.stringify(result, null, 2));
} catch (e) {
  console.error('Error:', e.message);
  process.exit(1);
}