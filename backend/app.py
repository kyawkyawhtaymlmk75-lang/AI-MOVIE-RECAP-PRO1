import os
import re
import shutil
import subprocess
import uuid
from pathlib import Path
from typing import List, Optional

import edge_tts
from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from fastapi.responses import FileResponse, JSONResponse
from pydantic import BaseModel, Field

app = FastAPI(title="AI Movie Recap Pro Backend")

BASE_DIR = Path("/tmp/recap_jobs")
BASE_DIR.mkdir(parents=True, exist_ok=True)

# ကျား၊ မ၊ ကလေး အသံများ (Myanmar / Multilingual fallback voices via edge-tts)
VOICE_MAP = {
    "male": "my-MM-ThihaNeural",
    "female": "my-MM-NilarNeural",
    "child": "en-US-AnaNeural",
}

# Emotion အလိုက် အသံနှုန်း (rate) နှင့် အသံအနိမ့်အမြင့် (pitch) ချိန်ညှိချက်
EMOTION_PRESETS = {
    "neutral": {"rate": "+0%", "pitch": "+0Hz"},
    "dramatic": {"rate": "-6%", "pitch": "-8Hz"},
    "excited": {"rate": "+12%", "pitch": "+12Hz"},
    "sad": {"rate": "-12%", "pitch": "-10Hz"},
    "suspense": {"rate": "-8%", "pitch": "-5Hz"},
}


class SceneItem(BaseModel):
    scene_index: int = Field(..., ge=1)
    text: str = Field(..., min_length=1)
    voice: str = Field(default="male")  # male | female | child
    emotion: str = Field(default="neutral")  # neutral | dramatic | excited | sad | suspense
    start_sec: Optional[float] = None
    duration_sec: Optional[float] = None


def format_srt_time(seconds: float) -> str:
    seconds = max(0.0, seconds)
    hours = int(seconds // 3600)
    minutes = int((seconds % 3600) // 60)
    secs = int(seconds % 60)
    millis = int(round((seconds - int(seconds)) * 1000))
    if millis == 1000:
        secs += 1
        millis = 0
    return f"{hours:02d}:{minutes:02d}:{secs:02d},{millis:03d}"


def build_srt_content(subtitles: List[tuple]) -> str:
    """subtitles: list of (start_sec, end_sec, text)"""
    lines = []
    for idx, (start_s, end_s, text) in enumerate(subtitles, start=1):
        clean_text = re.sub(r"\s+", " ", text.strip())
        lines.append(f"{idx}")
        lines.append(f"{format_srt_time(start_s)} --> {format_srt_time(end_s)}")
        lines.append(clean_text)
        lines.append("")
    return "\n".join(lines)


async def synthesize_voice(
    text: str,
    voice_key: str,
    emotion_key: str,
    output_mp3: Path,
) -> None:
    voice_name = VOICE_MAP.get(voice_key.lower(), VOICE_MAP["male"])
    preset = EMOTION_PRESETS.get(emotion_key.lower(), EMOTION_PRESETS["neutral"])
    communicate = edge_tts.Communicate(
        text=text,
        voice=voice_name,
        rate=preset["rate"],
        pitch=preset["pitch"],
    )
    await communicate.save(str(output_mp3))


def run_cmd(cmd: List[str]) -> None:
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(f"Command failed: {' '.join(cmd)}\nSTDERR: {proc.stderr}")


def get_media_duration(media_path: Path) -> float:
    cmd = [
        "ffprobe",
        "-v",
        "error",
        "-show_entries",
        "format=duration",
        "-of",
        "default=noprint_wrappers=1:nokey=1",
        str(media_path),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(f"ffprobe failed: {proc.stderr}")
    return float(proc.stdout.strip())


@app.get("/")
def health_check():
    return JSONResponse(
        {
            "status": "ok",
            "service": "ai-movie-recap-pro-backend",
            "voices_supported": list(VOICE_MAP.keys()),
            "emotions_supported": list(EMOTION_PRESETS.keys()),
            "rendering_mode": "chunk-based-parts",
        }
    )


@app.post("/render-part")
async def render_part(
    part_number: int = Form(...),
    scenes_json: str = Form(...),
    video_file: UploadFile = File(...),
):
    """
    ဗီဒီယိုအပိုင်းတစ်ခု (Part / Chunk) ကို Voiceover + Burmese Subtitle Burn-in ဖြင့် Render လုပ်ခြင်း
    """
    job_id = str(uuid.uuid4())[:8]
    job_dir = BASE_DIR / f"part_{part_number}_{job_id}"
    job_dir.mkdir(parents=True, exist_ok=True)

    try:
        raw_scenes = SceneItem.model_validate_json(scenes_json) if scenes_json.strip().startswith("{") else None
        if raw_scenes is not None:
            scenes = [raw_scenes]
        else:
            import json
            parsed_list = json.loads(scenes_json)
            if not isinstance(parsed_list, list) or len(parsed_list) == 0:
                raise ValueError("scenes_json must be a non-empty list of scenes.")
            scenes = [SceneItem(**item) for item in parsed_list]

        input_video = job_dir / f"input_{video_file.filename or 'clip.mp4'}"
        with open(input_video, "wb") as f:
            shutil.copyfileobj(video_file.file, f)

        video_duration = get_media_duration(input_video)

        # Scene တစ်ခုချင်းစီအတွက် အသံဖိုင်ထုတ်ပြီး Timing တွက်ချက်ခြင်း
        audio_clips = []
        srt_entries = []
        cursor_sec = 0.0

        for idx, scene in enumerate(scenes, start=1):
            start_t = scene.start_sec if scene.start_sec is not None else cursor_sec
            start_t = max(0.0, min(start_t, video_duration))

            mp3_path = job_dir / f"voice_{idx}.mp3"
            await synthesize_voice(scene.text, scene.voice, scene.emotion, mp3_path)
            voice_dur = get_media_duration(mp3_path)

            clip_dur = scene.duration_sec if scene.duration_sec is not None else voice_dur
            clip_dur = max(0.5, clip_dur)
            end_t = min(video_duration, start_t + max(voice_dur, clip_dur))

            # Scene video segment ဖြတ်ယူခြင်း
            seg_video = job_dir / f"seg_{idx}.mp4"
            run_cmd([
                "ffmpeg",
                "-y",
                "-ss",
                str(start_t),
                "-t",
                str(max(0.5, end_t - start_t)),
                "-i",
                str(input_video),
                "-an",
                "-c:v",
                "libx264",
                "-preset",
                "veryfast",
                "-crf",
                "23",
                str(seg_video),
            ])

            # Voiceover ကို segment ကြာချိန်နှင့် ကိုက်ညီအောင် ပေါင်းစပ်ခြင်း
            voiced_seg = job_dir / f"voiced_{idx}.mp4"
            run_cmd([
                "ffmpeg",
                "-y",
                "-i",
                str(seg_video),
                "-i",
                str(mp3_path),
                "-c:v",
                "copy",
                "-c:a",
                "aac",
                "-b:a",
                "128k",
                "-shortest",
                str(voiced_seg),
            ])

            actual_seg_dur = get_media_duration(voiced_seg)
            rel_start = sum(get_media_duration(p) for p in audio_clips)
            rel_end = rel_start + actual_seg_dur
            srt_entries.append((rel_start, rel_end, scene.text))
            audio_clips.append(voiced_seg)
            cursor_sec = end_t

        # Part အတွင်းရှိ Scene များကို ဆက်ခြင်း
        concat_list = job_dir / "concat.txt"
        concat_list.write_text(
            "\n".join(f"file '{p.as_posix()}'" for p in audio_clips),
            encoding="utf-8",
        )

        merged_part = job_dir / "merged_part.mp4"
        run_cmd([
            "ffmpeg",
            "-y",
            "-f",
            "concat",
            "-safe",
            "0",
            "-i",
            str(concat_list),
            "-c",
            "copy",
            str(merged_part),
        ])

        # Burmese Subtitle (.srt) ဖန်တီးပြီး Burn-in ထည့်ခြင်း
        srt_file = job_dir / "subtitles.srt"
        srt_file.write_text(build_srt_content(srt_entries), encoding="utf-8")

        final_part = job_dir / f"recap_part_{part_number}.mp4"
        subtitles_filter = (
            f"subtitles='{srt_file.as_posix()}':"
            "force_style='FontName=Noto Sans Myanmar,FontSize=20,PrimaryColour=&H00FFFFFF,OutlineColour=&H00000000,BorderStyle=3,Outline=2,Alignment=2,MarginV=28'"
        )
        run_cmd([
            "ffmpeg",
            "-y",
            "-i",
            str(merged_part),
            "-vf",
            subtitles_filter,
            "-c:v",
            "libx264",
            "-preset",
            "veryfast",
            "-crf",
            "23",
            "-c:a",
            "aac",
            "-b:a",
            "128k",
            str(final_part),
        ])

        return FileResponse(
            path=str(final_part),
            media_type="video/mp4",
            filename=f"recap_part_{part_number}.mp4",
        )

    except Exception as e:
        shutil.rmtree(job_dir, ignore_errors=True)
        raise HTTPException(status_code=500, detail=str(e))
    
