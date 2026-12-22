use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::ffi::{CStr, CString};
use std::fs::File;
use std::io::Read;
use std::os::raw::c_char;
use std::path::Path;
use std::time::Instant;
use zip::ZipArchive;

#[derive(Deserialize)]
struct RawChapterInput {
    arc: String,
    chapter: String,
    file_name: String,
    text: String,
}

#[derive(Deserialize)]
struct ExtractRequest {
    file_paths: Vec<String>,
    #[serde(default)]
    raw_chapters: Vec<RawChapterInput>,
    keywords: Vec<String>,
    #[serde(default = "default_context")]
    context_before: usize,
    #[serde(default = "default_context")]
    context_after: usize,
    #[serde(default)]
    dialogue_only: bool,
    #[serde(default)]
    whole_word: bool,
}

fn default_context() -> usize {
    1
}

#[derive(Serialize)]
struct SceneResult {
    id: String,
    arc: String,
    chapter: String,
    file_name: String,
    paragraphs: Vec<String>,
    matched_indices: Vec<usize>,
    match_count: usize,
    matched_terms: Vec<String>,
}

#[derive(Serialize)]
struct ExtractResponse {
    ok: bool,
    error: Option<String>,
    elapsed_ms: f64,
    chapters_scanned: usize,
    total_matches: usize,
    total_scenes: usize,
    scenes: Vec<SceneResult>,
}

struct ParsedChapter {
    arc: String,
    chapter: String,
    file_name: String,
    paragraphs: Vec<String>,
}

#[no_mangle]
pub extern "C" fn extract_mentions_json(request_ptr: *const c_char) -> *mut c_char {
    let result = std::panic::catch_unwind(|| {
        if request_ptr.is_null() {
            return make_error_json("Null request pointer passed to Rust engine");
        }
        let c_str = unsafe { CStr::from_ptr(request_ptr) };
        let req_str = match c_str.to_str() {
            Ok(s) => s,
            Err(_) => return make_error_json("Invalid UTF-8 request JSON"),
        };
        let req: ExtractRequest = match serde_json::from_str(req_str) {
            Ok(r) => r,
            Err(e) => return make_error_json(&format!("Invalid request JSON: {}", e)),
        };

        let resp = run_extraction(req);
        serde_json::to_string(&resp).unwrap_or_else(|e| make_error_json(&e.to_string()))
    });

    let json_out = match result {
        Ok(s) => s,
        Err(_) => make_error_json("Unexpected panic inside Rust extraction engine"),
    };

    let clean = json_out.replace('\0', "");
    CString::new(clean)
        .unwrap_or_else(|_| {
            CString::new(r#"{"ok":false,"error":"CString conversion failed"}"#).unwrap()
        })
        .into_raw()
}

#[no_mangle]
pub extern "C" fn free_rust_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

fn make_error_json(msg: &str) -> String {
    let resp = ExtractResponse {
        ok: false,
        error: Some(msg.to_string()),
        elapsed_ms: 0.0,
        chapters_scanned: 0,
        total_matches: 0,
        total_scenes: 0,
        scenes: Vec::new(),
    };
    serde_json::to_string(&resp)
        .unwrap_or_else(|_| r#"{"ok":false,"error":"Serialization error"}"#.to_string())
}

fn run_extraction(req: ExtractRequest) -> ExtractResponse {
    let start = Instant::now();

    let keywords: Vec<String> = req
        .keywords
        .into_iter()
        .map(|k| k.trim().to_string())
        .filter(|k| !k.is_empty())
        .collect();

    if keywords.is_empty() {
        return ExtractResponse {
            ok: true,
            error: None,
            elapsed_ms: start.elapsed().as_secs_f64() * 1000.0,
            chapters_scanned: 0,
            total_matches: 0,
            total_scenes: 0,
            scenes: Vec::new(),
        };
    }

    let keywords_lower: Vec<String> = keywords.iter().map(|k| k.to_lowercase()).collect();
    let mut chapters: Vec<ParsedChapter> = Vec::new();
    let mut warnings: Vec<String> = Vec::new();

    for raw in req.raw_chapters {
        let paragraphs = split_plain_paragraphs(&raw.text);
        if !paragraphs.is_empty() {
            chapters.push(ParsedChapter {
                arc: raw.arc,
                chapter: raw.chapter,
                file_name: raw.file_name,
                paragraphs,
            });
        }
    }

    for path_str in &req.file_paths {
        let path = Path::new(path_str);
        let file_name = path
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or("Unknown")
            .to_string();
        let ext = path
            .extension()
            .and_then(|s| s.to_str())
            .unwrap_or("")
            .to_lowercase();

        let parsed = match ext.as_str() {
            "epub" => parse_epub_file(path, &file_name),
            "html" | "htm" | "xhtml" => parse_html_file(path, &file_name),
            _ => parse_txt_file(path, &file_name),
        };

        match parsed {
            Ok(mut chs) => chapters.append(&mut chs),
            Err(e) => warnings.push(format!("{}: {}", file_name, e)),
        }
    }

    let chapters_scanned = chapters.len();
    let mut scenes: Vec<SceneResult> = Vec::new();
    let mut total_matches: usize = 0;
    let mut scene_counter: usize = 0;

    for ch in chapters {
        let para_count = ch.paragraphs.len();
        if para_count == 0 {
            continue;
        }

        let mut hit_indices: Vec<(usize, Vec<String>)> = Vec::new();

        for (idx, para) in ch.paragraphs.iter().enumerate() {
            if req.dialogue_only && !is_dialogue_paragraph(para) {
                continue;
            }
            let lower = para.to_lowercase();
            let mut matched_here: Vec<String> = Vec::new();
            for (k_orig, k_low) in keywords.iter().zip(keywords_lower.iter()) {
                let found = if req.whole_word {
                    contains_whole_word(&lower, k_low)
                } else {
                    lower.contains(k_low.as_str())
                };
                if found {
                    matched_here.push(k_orig.clone());
                }
            }
            if !matched_here.is_empty() {
                hit_indices.push((idx, matched_here));
            }
        }

        if hit_indices.is_empty() {
            continue;
        }

        let mut ranges: Vec<(usize, usize, Vec<usize>, Vec<String>)> = Vec::new();

        for (hit_idx, terms) in hit_indices {
            total_matches += 1;
            let win_start = hit_idx.saturating_sub(req.context_before);
            let win_end = (hit_idx + req.context_after).min(para_count - 1);

            if let Some(last) = ranges.last_mut() {
                if win_start <= last.1 + 1 {
                    if win_end > last.1 {
                        last.1 = win_end;
                    }
                    last.2.push(hit_idx);
                    for t in terms {
                        if !last.3.contains(&t) {
                            last.3.push(t);
                        }
                    }
                    continue;
                }
            }
            ranges.push((win_start, win_end, vec![hit_idx], terms));
        }

        for (win_start, win_end, abs_hits, terms) in ranges {
            scene_counter += 1;
            let slice_paras = ch.paragraphs[win_start..=win_end].to_vec();
            let rel_hits: Vec<usize> = abs_hits.iter().map(|&h| h - win_start).collect();
            let match_count = rel_hits.len();
            scenes.push(SceneResult {
                id: format!("sc_{}", scene_counter),
                arc: ch.arc.clone(),
                chapter: ch.chapter.clone(),
                file_name: ch.file_name.clone(),
                paragraphs: slice_paras,
                matched_indices: rel_hits,
                match_count,
                matched_terms: terms,
            });
        }
    }

    let elapsed_ms = start.elapsed().as_secs_f64() * 1000.0;
    let total_scenes = scenes.len();

    ExtractResponse {
        ok: true,
        error: if warnings.is_empty() {
            None
        } else {
            Some(warnings.join(" | "))
        },
        elapsed_ms,
        chapters_scanned,
        total_matches,
        total_scenes,
        scenes,
    }
}

fn is_dialogue_paragraph(para: &str) -> bool {
    if para.contains('"')
        || para.contains('“')
        || para.contains('”')
        || para.contains('「')
        || para.contains('」')
        || para.contains('『')
        || para.contains('』')
    {
        return true;
    }
    if let Some(colon_pos) = para.find(':') {
        if colon_pos > 0 && colon_pos <= 32 {
            let prefix = para[..colon_pos].trim();
            if !prefix.is_empty() && prefix.split_whitespace().count() <= 4 {
                return true;
            }
        }
    }
    false
}

fn contains_whole_word(haystack: &str, needle: &str) -> bool {
    if needle.is_empty() {
        return false;
    }
    let h_bytes = haystack.as_bytes();
    let n_len = needle.len();
    let mut start = 0;
    while let Some(pos) = haystack[start..].find(needle) {
        let abs = start + pos;
        let before_ok = abs == 0
            || !haystack[..abs]
                .chars()
                .next_back()
                .map(|c| c.is_alphanumeric() || c == '_')
                .unwrap_or(false);
        let after_idx = abs + n_len;
        let after_ok = after_idx >= h_bytes.len()
            || !haystack[after_idx..]
                .chars()
                .next()
                .map(|c| c.is_alphanumeric() || c == '_')
                .unwrap_or(false);
        if before_ok && after_ok {
            return true;
        }
        start = abs + needle.chars().next().map(|c| c.len_utf8()).unwrap_or(1);
    }
    false
}

fn detect_arc_label(source: &str, fallback_filename: &str) -> String {
    let combined = format!("{} {}", source, fallback_filename);
    let lower = combined.to_lowercase();

    for route in [
        "pride if",
        "wrath if",
        "sloth if",
        "greed if",
        "gluttony if",
        "lust if",
        "aganau if",
        "mimigau if",
    ] {
        if lower.contains(route) {
            return route
                .split_whitespace()
                .map(|w| {
                    if w == "if" {
                        "IF".to_string()
                    } else {
                        let mut c = w.chars();
                        match c.next() {
                            None => String::new(),
                            Some(f) => f.to_uppercase().collect::<String>() + c.as_str(),
                        }
                    }
                })
                .collect::<Vec<_>>()
                .join(" ");
        }
    }

    if let Some(num) = extract_number_after(&lower, "arc") {
        return format!("Arc {}", num);
    }
    if let Some(num) = extract_number_after(&lower, "volume")
        .or_else(|| extract_number_after(&lower, "vol."))
        .or_else(|| extract_number_after(&lower, "vol"))
    {
        return format!("Volume {}", num);
    }
    if let Some(num) = extract_number_after(&lower, "ex") {
        return format!("EX {}", num);
    }

    let stem = Path::new(fallback_filename)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or(fallback_filename)
        .replace('_', " ")
        .replace('-', " ");
    let trimmed = stem.trim();
    if trimmed.len() > 26 {
        format!("{}…", trimmed.chars().take(25).collect::<String>())
    } else if trimmed.is_empty() {
        "Archive".to_string()
    } else {
        trimmed.to_string()
    }
}

fn extract_number_after(text: &str, marker: &str) -> Option<String> {
    let mut offset = 0;
    while let Some(pos) = text[offset..].find(marker) {
        let abs = offset + pos;
        let before_ok = abs == 0
            || !text[..abs]
                .chars()
                .next_back()
                .map(|c| c.is_alphabetic())
                .unwrap_or(false);
        let after = &text[abs + marker.len()..];
        if before_ok {
            let skipped = after
                .trim_start_matches(|c: char| c == ' ' || c == '_' || c == '-' || c == '.' || c == ':');
            let digits: String = skipped.chars().take_while(|c| c.is_ascii_digit()).collect();
            if !digits.is_empty() {
                return Some(digits);
            }
        }
        offset = abs + marker.len();
    }
    None
}

fn parse_txt_file(path: &Path, file_name: &str) -> Result<Vec<ParsedChapter>, String> {
    let bytes = std::fs::read(path).map_err(|e| e.to_string())?;
    let text = String::from_utf8_lossy(&bytes).into_owned();
    let default_arc = detect_arc_label("", file_name);

    let mut chapters: Vec<ParsedChapter> = Vec::new();
    let mut current_title = Path::new(file_name)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Document")
        .to_string();
    let mut current_arc = default_arc;
    let mut current_lines: Vec<String> = Vec::new();

    for raw_line in text.lines() {
        let line = raw_line.trim();
        if is_chapter_heading_line(line) {
            let chunk = current_lines.join("\n");
            let paras = split_plain_paragraphs(&chunk);
            if !paras.is_empty() {
                chapters.push(ParsedChapter {
                    arc: current_arc.clone(),
                    chapter: current_title.clone(),
                    file_name: file_name.to_string(),
                    paragraphs: paras,
                });
            }
            current_lines.clear();
            let detected = detect_arc_label(line, "");
            if detected.starts_with("Arc ") || detected.starts_with("Volume ") {
                current_arc = detected;
            }
            current_title = line.to_string();
        } else {
            current_lines.push(raw_line.to_string());
        }
    }

    let tail_chunk = current_lines.join("\n");
    let tail_paras = split_plain_paragraphs(&tail_chunk);
    if !tail_paras.is_empty() {
        chapters.push(ParsedChapter {
            arc: current_arc,
            chapter: current_title,
            file_name: file_name.to_string(),
            paragraphs: tail_paras,
        });
    }

    Ok(chapters)
}

fn is_chapter_heading_line(line: &str) -> bool {
    if line.is_empty() || line.len() > 110 {
        return false;
    }
    let lower = line.to_lowercase();
    for prefix in [
        "chapter ",
        "ch. ",
        "ch ",
        "prologue",
        "epilogue",
        "interlude",
        "intermission",
        "side story",
        "afterword",
        "arc ",
        "act ",
        "part ",
    ] {
        if lower.starts_with(prefix) {
            return true;
        }
    }
    if line.starts_with('第') && (line.contains('章') || line.contains('話')) {
        return true;
    }
    false
}

fn parse_html_file(path: &Path, file_name: &str) -> Result<Vec<ParsedChapter>, String> {
    let bytes = std::fs::read(path).map_err(|e| e.to_string())?;
    let html = String::from_utf8_lossy(&bytes).into_owned();
    let title = extract_html_title(&html).unwrap_or_else(|| {
        Path::new(file_name)
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or(file_name)
            .to_string()
    });
    let arc = detect_arc_label(&title, file_name);
    let paragraphs = html_to_paragraphs(&html);
    if paragraphs.is_empty() {
        return Ok(Vec::new());
    }
    Ok(vec![ParsedChapter {
        arc,
        chapter: title,
        file_name: file_name.to_string(),
        paragraphs,
    }])
}

fn parse_epub_file(path: &Path, file_name: &str) -> Result<Vec<ParsedChapter>, String> {
    let file = File::open(path).map_err(|e| e.to_string())?;
    let mut archive = ZipArchive::new(file).map_err(|e| format!("Invalid EPUB ZIP: {}", e))?;

    let opf_path = read_zip_string(&mut archive, "META-INF/container.xml")
        .and_then(|xml| extract_xml_attr(&xml, "full-path"))
        .or_else(|| find_first_with_ext(&mut archive, ".opf"));

    let mut book_title = String::new();
    let mut spine_files: Vec<String> = Vec::new();

    if let Some(ref opf) = opf_path {
        let base_dir = match opf.rfind('/') {
            Some(pos) => &opf[..=pos],
            None => "",
        };

        if let Some(opf_xml) = read_zip_string(&mut archive, opf) {
            if let Some(dc_t) = extract_tag_inner_text(&opf_xml, "dc:title")
                .or_else(|| extract_tag_inner_text(&opf_xml, "title"))
            {
                book_title = decode_html_entities(&dc_t).trim().to_string();
            }

            let manifest = parse_opf_manifest(&opf_xml);
            let spine_ids = parse_opf_spine(&opf_xml);

            for idref in spine_ids {
                if let Some(href) = manifest.get(&idref) {
                    let decoded_href = url_decode_basic(href);
                    let clean_href = decoded_href.split('#').next().unwrap_or(&decoded_href);
                    let full = normalize_zip_path(base_dir, clean_href);
                    spine_files.push(full);
                }
            }
        }
    }

    if spine_files.is_empty() {
        let mut names: Vec<String> = Vec::new();
        for i in 0..archive.len() {
            if let Ok(entry) = archive.by_index(i) {
                let name = entry.name().to_string();
                let low = name.to_lowercase();
                if (low.ends_with(".xhtml") || low.ends_with(".html") || low.ends_with(".htm"))
                    && !low.contains("toc")
                    && !low.contains("nav.")
                {
                    names.push(name);
                }
            }
        }
        names.sort();
        spine_files = names;
    }

    let arc = detect_arc_label(&book_title, file_name);
    let mut chapters: Vec<ParsedChapter> = Vec::new();

    for (idx, entry_path) in spine_files.iter().enumerate() {
        let html = match read_zip_string_case_fallback(&mut archive, entry_path) {
            Some(s) => s,
            None => continue,
        };
        let paragraphs = html_to_paragraphs(&html);
        if paragraphs.is_empty() {
            continue;
        }
        let chapter_title = extract_html_title(&html).unwrap_or_else(|| {
            if let Some(first) = paragraphs.first() {
                if first.len() <= 90 && (is_chapter_heading_line(first) || paragraphs.len() > 2) {
                    return first.clone();
                }
            }
            format!("Section {}", idx + 1)
        });

        chapters.push(ParsedChapter {
            arc: arc.clone(),
            chapter: chapter_title,
            file_name: file_name.to_string(),
            paragraphs,
        });
    }

    Ok(chapters)
}

fn read_zip_string(archive: &mut ZipArchive<File>, name: &str) -> Option<String> {
    let mut entry = archive.by_name(name).ok()?;
    let mut buf = Vec::new();
    entry.read_to_end(&mut buf).ok()?;
    Some(String::from_utf8_lossy(&buf).into_owned())
}

fn read_zip_string_case_fallback(archive: &mut ZipArchive<File>, target: &str) -> Option<String> {
    if let Some(s) = read_zip_string(archive, target) {
        return Some(s);
    }
    let target_low = target.to_lowercase();
    let mut matched_name: Option<String> = None;
    for i in 0..archive.len() {
        if let Ok(entry) = archive.by_index(i) {
            if entry.name().to_lowercase() == target_low {
                matched_name = Some(entry.name().to_string());
                break;
            }
        }
    }
    matched_name.and_then(|n| read_zip_string(archive, &n))
}

fn find_first_with_ext(archive: &mut ZipArchive<File>, ext: &str) -> Option<String> {
    for i in 0..archive.len() {
        if let Ok(entry) = archive.by_index(i) {
            if entry.name().to_lowercase().ends_with(ext) {
                return Some(entry.name().to_string());
            }
        }
    }
    None
}

fn normalize_zip_path(base_dir: &str, href: &str) -> String {
    let combined = if base_dir.is_empty() {
        href.to_string()
    } else {
        format!("{}{}", base_dir, href)
    };
    let mut parts: Vec<&str> = Vec::new();
    for seg in combined.split('/') {
        match seg {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            other => parts.push(other),
        }
    }
    parts.join("/")
}

fn url_decode_basic(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(hi), Some(lo)) = (hex_val(bytes[i + 1]), hex_val(bytes[i + 2])) {
                out.push((hi << 4) | lo);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn hex_val(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

fn extract_xml_attr(tag: &str, attr_name: &str) -> Option<String> {
    let lower = tag.to_ascii_lowercase();
    let pattern = format!("{}=", attr_name.to_ascii_lowercase());
    let mut search_from = 0;
    while let Some(pos) = lower[search_from..].find(&pattern) {
        let abs = search_from + pos;
        let before_ok = abs == 0
            || tag[..abs]
                .chars()
                .next_back()
                .map(|c| c.is_whitespace() || c == '<')
                .unwrap_or(false);
        if before_ok {
            let rest = tag[abs + pattern.len()..].trim_start();
            let mut chars = rest.chars();
            if let Some(quote) = chars.next() {
                if quote == '"' || quote == '\'' {
                    let val: String = chars.take_while(|&c| c != quote).collect();
                    return Some(val);
                }
            }
        }
        search_from = abs + pattern.len();
    }
    None
}

fn parse_opf_manifest(opf: &str) -> HashMap<String, String> {
    let mut map = HashMap::new();
    let mut cursor = 0;
    let bytes = opf.as_bytes();
    while cursor < bytes.len() {
        let rel_lt = match opf[cursor..].find('<') {
            Some(p) => p,
            None => break,
        };
        let start = cursor + rel_lt;
        let rel_gt = match opf[start..].find('>') {
            Some(p) => p,
            None => break,
        };
        let end = start + rel_gt + 1;
        let tag = &opf[start..end];
        let trimmed = tag.trim_start_matches('<').trim_start();
        let lower_prefix: String = trimmed.chars().take(6).collect::<String>().to_lowercase();
        if lower_prefix.starts_with("item")
            && trimmed
                .chars()
                .nth(4)
                .map(|c| c.is_whitespace())
                .unwrap_or(false)
        {
            if let (Some(id), Some(href)) =
                (extract_xml_attr(tag, "id"), extract_xml_attr(tag, "href"))
            {
                map.insert(id, href);
            }
        }
        cursor = end;
    }
    map
}

fn parse_opf_spine(opf: &str) -> Vec<String> {
    let mut ids = Vec::new();
    let mut cursor = 0;
    while cursor < opf.len() {
        let rel_lt = match opf[cursor..].find('<') {
            Some(p) => p,
            None => break,
        };
        let start = cursor + rel_lt;
        let rel_gt = match opf[start..].find('>') {
            Some(p) => p,
            None => break,
        };
        let end = start + rel_gt + 1;
        let tag = &opf[start..end];
        let trimmed = tag.trim_start_matches('<').trim_start();
        let lower_prefix: String = trimmed.chars().take(8).collect::<String>().to_lowercase();
        if lower_prefix.starts_with("itemref")
            && trimmed
                .chars()
                .nth(7)
                .map(|c| c.is_whitespace())
                .unwrap_or(false)
        {
            if let Some(idref) = extract_xml_attr(tag, "idref") {
                ids.push(idref);
            }
        }
        cursor = end;
    }
    ids
}

fn extract_tag_inner_text(html: &str, tag_name: &str) -> Option<String> {
    let lower = html.to_ascii_lowercase();
    let open_pat = format!("<{}", tag_name.to_ascii_lowercase());
    let close_pat = format!("</{}", tag_name.to_ascii_lowercase());
    let start_tag = lower.find(&open_pat)?;
    let after_open = lower[start_tag..].find('>')? + start_tag + 1;
    let end_tag = lower[after_open..].find(&close_pat)? + after_open;
    let raw = &html[after_open..end_tag];
    let stripped = strip_all_tags(raw);
    let cleaned = normalize_whitespace(&decode_html_entities(&stripped));
    if cleaned.is_empty() {
        None
    } else {
        Some(cleaned)
    }
}

fn extract_html_title(html: &str) -> Option<String> {
    for tag in ["h1", "h2", "h3", "title"] {
        if let Some(t) = extract_tag_inner_text(html, tag) {
            let low = t.to_lowercase();
            if !t.is_empty()
                && t.len() <= 140
                && low != "unknown"
                && low != "untitled"
                && low != "document"
                && !low.ends_with(".xhtml")
                && !low.ends_with(".html")
            {
                return Some(t);
            }
        }
    }
    None
}

fn strip_all_tags(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut in_tag = false;
    for ch in input.chars() {
        match ch {
            '<' => in_tag = true,
            '>' => in_tag = false,
            _ if !in_tag => out.push(ch),
            _ => {}
        }
    }
    out
}

fn html_to_paragraphs(html: &str) -> Vec<String> {
    let mut out = String::with_capacity(html.len() / 2);
    let chars: Vec<char> = html.chars().collect();
    let len = chars.len();
    let mut i = 0;
    let mut skip_tag: Option<&str> = None;

    while i < len {
        if chars[i] == '<' {
            let mut j = i + 1;
            while j < len && chars[j] != '>' {
                j += 1;
            }
            let tag_str: String = chars[i + 1..j.min(len)].iter().collect();
            let trimmed = tag_str.trim();
            let is_closing = trimmed.starts_with('/');
            let name_part = trimmed
                .trim_start_matches('/')
                .split(|c: char| c.is_whitespace() || c == '/')
                .next()
                .unwrap_or("")
                .to_lowercase();

            if let Some(skipping) = skip_tag {
                if is_closing && name_part == skipping {
                    skip_tag = None;
                }
            } else {
                match name_part.as_str() {
                    "head" if !is_closing => skip_tag = Some("head"),
                    "style" if !is_closing => skip_tag = Some("style"),
                    "script" if !is_closing => skip_tag = Some("script"),
                    "p" | "div" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "li"
                    | "blockquote" | "section" | "article" | "tr" | "br" | "hr" => {
                        out.push_str("\n\n");
                    }
                    _ => {}
                }
            }
            i = if j < len { j + 1 } else { len };
        } else {
            if skip_tag.is_none() {
                out.push(chars[i]);
            }
            i += 1;
        }
    }

    let decoded = decode_html_entities(&out);
    split_plain_paragraphs(&decoded)
}

fn split_plain_paragraphs(text: &str) -> Vec<String> {
    let normalized = text.replace("\r\n", "\n").replace('\r', "\n");
    let raw_blocks: Vec<String> = normalized
        .split("\n\n")
        .map(normalize_whitespace)
        .filter(|p| !p.is_empty())
        .collect();

    if raw_blocks.len() <= 2 && normalized.matches('\n').count() > 6 {
        return normalized
            .lines()
            .map(normalize_whitespace)
            .filter(|p| !p.is_empty())
            .collect();
    }

    raw_blocks
}

fn normalize_whitespace(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut last_space = true;
    for ch in s.chars() {
        if ch.is_whitespace() || ch == '\u{00A0}' {
            if !last_space {
                out.push(' ');
                last_space = true;
            }
        } else {
            out.push(ch);
            last_space = false;
        }
    }
    if out.ends_with(' ') {
        out.pop();
    }
    out
}

fn decode_html_entities(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let bytes = input.as_bytes();
    let mut i = 0;

    while i < bytes.len() {
        if bytes[i] == b'&' {
            if let Some(semi_rel) = input[i..].find(';') {
                if semi_rel <= 12 {
                    let entity = &input[i + 1..i + semi_rel];
                    if let Some(rep) = decode_single_entity(entity) {
                        out.push_str(&rep);
                        i += semi_rel + 1;
                        continue;
                    }
                }
            }
        }
        let ch = input[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

fn decode_single_entity(entity: &str) -> Option<String> {
    match entity {
        "amp" => Some("&".to_string()),
        "lt" => Some("<".to_string()),
        "gt" => Some(">".to_string()),
        "quot" => Some("\"".to_string()),
        "apos" => Some("'".to_string()),
        "nbsp" => Some(" ".to_string()),
        "mdash" => Some("—".to_string()),
        "ndash" => Some("–".to_string()),
        "hellip" => Some("…".to_string()),
        "lsquo" => Some("‘".to_string()),
        "rsquo" => Some("’".to_string()),
        "ldquo" => Some("“".to_string()),
        "rdquo" => Some("”".to_string()),
        _ if entity.starts_with("#x") || entity.starts_with("#X") => {
            u32::from_str_radix(&entity[2..], 16)
                .ok()
                .and_then(char::from_u32)
                .map(|c| c.to_string())
        }
        _ if entity.starts_with('#') => entity[1..]
            .parse::<u32>()
            .ok()
            .and_then(char::from_u32)
            .map(|c| c.to_string()),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_three_paragraph_context_and_merge() {
        let req = ExtractRequest {
            file_paths: vec![],
            raw_chapters: vec![RawChapterInput {
                arc: "Arc 4".to_string(),
                chapter: "Chapter 75: Love".to_string(),
                file_name: "arc4.epub".to_string(),
                text: "Para zero.\n\nPara one before.\n\nSatella smiled softly.\n\nPara three after.\n\nUnrelated filler.\n\nAnother filler.\n\nBefore second hit.\n\nSatella spoke again.\n\nAfter second hit.".to_string(),
            }],
            keywords: vec!["Satella".to_string()],
            context_before: 1,
            context_after: 1,
            dialogue_only: false,
            whole_word: false,
        };
        let resp = run_extraction(req);
        assert!(resp.ok);
        assert_eq!(resp.total_matches, 2);
        assert_eq!(resp.total_scenes, 2);
        assert_eq!(resp.scenes[0].paragraphs.len(), 3);
        assert_eq!(resp.scenes[0].matched_indices, vec![1]);
    }

    #[test]
    fn test_arc_detection() {
        assert_eq!(detect_arc_label("Re:Zero Arc 4 Web Novel", "file.epub"), "Arc 4");
        assert_eq!(detect_arc_label("", "rezero_vol13.epub"), "Volume 13");
        assert_eq!(detect_arc_label("Greed IF Route", "greed.txt"), "Greed IF");
    }
}
