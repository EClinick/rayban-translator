# rayban-translator

Phone-free live translator for Ray-Ban Meta smart glasses. The glasses act as a Bluetooth headset for a Mac, which recognizes speech and speaks translations locally. Only the text to translate is sent to OpenAI, using your ChatGPT plan.

This is a Phase 0 prototype. See the [report](docs/phase0-report.md) for findings, pairing steps and the commands to run.

```bash
scripts/setup.sh
.venv/bin/python scripts/latency_bench.py --output MacBook
.venv/bin/python -m unittest
```

Engines, audio devices and the backend are chosen in `config.toml`.

## License

[MIT](LICENSE)
