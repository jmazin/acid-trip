# Building the lesson pages

The four SQL files in `workshop/trip/exercises/` are the source for the grouped lesson pages in `dist/`. The generator splits the first three exercises into shorter lessons. After editing an exercise, run the generator from the project directory with Python 3.

macOS:

```sh
python3 workshop/trip/tools/build_site.py
```

Windows (PowerShell):

```powershell
py -3 workshop/trip/tools/build_site.py
```

The generator updates the lesson pages and their index. It also uses the root `README.md` for the index setup instructions and `docs/docker.md` for the linked Docker explanation, so rebuild after changing either file. The transfer simulation in `dist/transfer/` is maintained separately.

## Previewing the website

From the project directory, run the following command (requires Node.js and npm):

```sh
npx live-server dist --port=8000
```

Open <http://localhost:8000/> for the lessons and setup instructions, or <http://localhost:8000/transfer/> for the transfer simulation.
