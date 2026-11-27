# genctl

Обвязка (wrapper) для движка генерации изображений
[TheNoise](https://github.com/lemonade-sdk/thenoise) с предконфигурированными
профилями.

TheNoise требует длинные пути к чекпойнтам (`--dit`, `--vae`,
`--text-encoder`) и знание хороших дефолтов (steps, CFG, sampler) для каждой
модели. genctl прячет это за именованными профилями:

```sh
genctl generate anima "a fox walking in the snow" --out fox.png
```

Статус: **спецификация в работе** — концепт обсуждается, код появится после
утверждения спеки.
