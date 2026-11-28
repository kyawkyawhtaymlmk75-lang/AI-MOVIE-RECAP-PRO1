from fastapi import FastAPI
from fastapi.responses import JSONResponse

app = FastAPI(title="AI Movie Recap Pro Backend")


@app.get("/")
def health_check():
    return JSONResponse(
        {
            "status": "ok",
            "service": "ai-movie-recap-pro-backend",
            "features": [
                "myanmar-voiceover-male-female-child",
                "emotion-timing-control",
                "burmese-subtitles",
                "chunk-based-rendering",
            ],
        }
    )
  
