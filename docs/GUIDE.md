# Инструкция: FSR 4.1.2 на Mac

## 1. Что нужно

- Mac на Apple Silicon (быстрее всего на M5, подробнее: [HARDWARE.md](HARDWARE.md))
- macOS 26+ и CrossOver 24+ с D3DMetal для игр Windows.
- Для готовой сборки OmniScale не нужны Xcode, Metal Toolchain или Python.
  Если Rosetta установлена, приложение дополнительно проверит загрузку
  библиотеки x86_64. Самому CrossOver для запуска игры может понадобиться Rosetta.

## 2. Установка в CrossOver через OmniScale

В OmniScale игры и бутылки CrossOver находятся в одном списке.

1. Запустите установщик `.pkg`, подтвердите установку и откройте **OmniScale**
   в папке «Программы» от имени администратора.
2. Закройте игры и все бутылки, использующие эту копию CrossOver.
3. Найдите бутылку в списке. Если её там нет, выберите
   **Добавить → Выбрать папку бутылки…** и укажите папку с `cxbottle.conf`.
4. Выберите **Интеграция с играми → Сделать по умолчанию** в OmniScale, затем нажмите
   **Установить** или **Переустановить** для каждой нужной бутылки.
5. Запустите игру в CrossOver и включите **DLSS Super Resolution**.
   Масштабированием и генерацией кадров управляет выбранный провайдер.
   Без совместимого провайдера игра использует системный MetalFX.
   После смены провайдера перезапустите игру.

На CrossOver 24/25 установщик создаёт копию D3DMetal. На CrossOver 26
он меняет D3DMetal внутри приложения и сохраняет оригинал рядом под именем
`D3DMetal.fsr4-original`. Для этого macOS может запросить разрешение на
управление приложениями. Удаление из последней бутылки восстановит оригинал.

После обновления CrossOver или OmniScale откройте **Настроить** и выберите
**Обновить интеграцию** или **Переустановить**. Для отмены установки нажмите **Удалить…**. Файлы
OmniScale находятся в `~/Library/Application Support/fsr4-native-macos`.
В архиве CrossOver также есть [готовая утилита для Терминала](../tools/crossover/INSTALL.md).

## 3. Установка из исходников (Терминал)

Для сборки установщика нужны Xcode и Python 3. Провайдер установите
отдельно и сделайте его основным до запуска игры.

1. Полностью закройте игру и её бутылку.
2. Выполните:

   ```sh
   python3 tools/crossover/crossover_fsr4.py install
   ```

   Если бутылка одна, она выбирается сама. Если их несколько, добавьте
   `--bottle "Имя бутылки"` (или путь к `cxbottle.conf`).
3. Запустите игру и включите в настройках **DLSS**.

## 4. Режимы в игре

Если выбран провайдер OmniScale, меняйте режим в приложении OmniScale.
По умолчанию используется Lite. Там же доступна генерация кадров
(для игр с включённым **DLSS Frame Generation**). С версии v4.1 ANR работает на
**FG-V.B20** с любым разрешением от `640x360` до `7680x4320`, нативным цветом
(`srgb8`/`pq10`/`scrgb16`) и нейроускорителями M5 (MPP NAX). Веса ANR не входят
в релиз и готовятся локально из `anr-fg-V.B20-addon.zip`; подробнее:
[ANR_RESEARCH.md](ANR_RESEARCH.md).

## 5. Как всё вернуть

В приложении: выберите бутылку и нажмите **Удалить…**. Из Терминала:

```sh
python3 tools/crossover/crossover_fsr4.py restore --bottle "/path/to/cxbottle.conf"
```

Затем перезапустите бутылку. В CrossOver 24/25 установщик `CrossOver.app` не
меняет. В CrossOver 26 restore возвращает оригинальный D3DMetal из
`D3DMetal.fsr4-original` и удаляет `.fsr4-original` и `libMFXSwitchRuntimeOptIn.dylib`.

Если тот же фреймворк ещё использует другая бутылка, restore снимет ключи
только у выбранной и оставит фреймворк пропатченным. Оригинал вернёт последняя. Откатывайте
патч перед обновлением CrossOver: если CrossOver уже обновился, restore удалит
устаревшие файлы, не трогая новый фреймворк.

## 6. Если что-то не так

- Установка не удалась: откройте раздел **Лог** и нажмите **Скопировать лог**,
  приложите его к issue на GitHub.
- `cannot write …/D3DMetal.framework/Versions/A`: разрешите **Терминал** или
  **OmniScale** в **Системные настройки → Конфиденциальность и
  безопасность → App Management**, закройте CrossOver и повторите.
- Если виден только MetalFX, проверьте выбор провайдера и переустановите
  интеграцию в нужной бутылке после обновления CrossOver.
- Подробности: [CROSSOVER.md](CROSSOVER.md).

## Для продвинутых

### Настройки через окружение бутылки

Следующие параметры относятся к экспериментальной сборке из исходников.

| Переменная | Значения |
| --- | --- |
| `FSR4_PROFILE` | `int8-lite` (по умолчанию), `int8-lite-pixfix`, `int8-lite-lossy`, `lossy2` (FSR 4.1.2 Lossy), `exact-fast` (FSR 4.1.2 Exact), `exact`, `fsr4`; tiled только как сохранённый/CLI-профиль |
| `FSR4_VERSION` | `4.1.2` (по умолчанию), `4.1.1` или `4.0.2` |
| `FSR4_MODEL` | `auto`, `i8mpp`, `simd` (M1–M4, по умолчанию там), `scalar`, `reference` |
| `FSR4_SHARPNESS`, `FSR4_RCAS` | Резкость (по умолчанию RCAS 0.4) |
| `FSR4_OPTIMIZE` | `1` по умолчанию, `0` отключает оптимизации |
| `FSR4_COMPILE` | `0` запрещает компиляцию недостающих шейдеров |

`exact` (битово-точный эталон) доступен только через `FSR4_PROFILE`.

### Запуск без игры

```sh
tools/bin/gen_testcase testcases/quality411 quality 1280 720 1920 1080 8
tools/bin/fsr4mac testcases/quality411 out/lite --fsr-version 4.1.2 --profile int8-lite
tools/bin/fsr4mac testcases/quality411 out/bench --fsr-version 4.1.2 --profile int8-lite --bench 10
tools/bin/fsr4mac testcases/quality411 out/lossy --fsr-version 4.1.1 --profile lossy2 --bench 10
```

Результат: PNG, `.bin` и `run.json`. Формат входа:
[TESTDATA.md](../TESTDATA.md), [FSR411_INPUT_CONTRACT.md](FSR411_INPUT_CONTRACT.md).
Методика замеров: [BENCHMARK.md](../BENCHMARK.md).

### Тесты

```sh
make test
make build-fsr411-tests
make test-fsr411-gpu
```

Старая модель 4.0.2: [GUIDE_FSR402.md](GUIDE_FSR402.md).
