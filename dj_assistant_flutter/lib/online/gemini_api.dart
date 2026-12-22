/// The model that listens, reads names, answers from Google Search and is
/// the Assistant. Checked against ai.google.dev/gemini-api/docs/models
/// (stable, audio input, structured output, search and function calling).
const geminiFlashModel = 'gemini-3.8-flash';

/// The multimodal embedding model (audio + text → one vector).
const geminiEmbeddingModel = 'gemini-embedding-2';

/// The Gemini API's REST host. (`googleapis.com` itself serves nothing:
/// the Generative Language API lives on this subdomain.)
const geminiApiBase = 'https://generativelanguage.googleapis.com/v1beta';
