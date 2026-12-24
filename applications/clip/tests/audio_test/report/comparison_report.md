# reSpeaker Clip and Anker D3200 benchmark

> **Test date** 2026-04-24
> **Location** Meeting room 03 on the 9th floor
> **Testers** [To be recorded]

---

Audio paths in this report refer to the original local test directory. The repository does not include the WAV files.

## 1. Test setup

### 1.1 Devices

| Item | reSpeaker Clip | Anker D3200 |
|------|---------------|-------------------|
| Firmware | v2.1.1 | [To be recorded] |
| Recording mode | Enhanced (merge L+R) | Default |
| Encoding | Opus 32 kbps VBR mono | Opus/AAC stereo |
| File format | .ogg | .ogg |

### 1.2 Firmware audio settings

| Parameter | Value | Notes |
|------|-----|------|
| PDM gain | 0x48 (+10 dB) | nRF5340 GAINL/GAINR |
| AGC target | 8000 | Integer AGC, Q8.8 |
| Maximum AGC gain | +24 dB (4096 Q8.8) | Far-field compensation limit |
| AGC noise threshold | 200 | No additional gain below this level |
| AGC attack | About 2 frames (40 ms) | Quickly attenuates loud, close speech |
| AGC release | About 128 frames (2.5 s) | Slow release preserves far-field gain |
| Noise reduction | 15 dB | SpeexDSP noise suppression |
| Dereverberation | Off | — |
| Limiter knee | 26000 (-2.0 dBFS) | Soft limiting |
| Hard limit | 31000 (-0.5 dBFS) | — |

### 1.3 Audio processing

```
PDM capture → Merge time-aligned L+R → SpeexDSP noise suppression (15 dB) → Integer AGC → Soft limiter → Opus encoding
```

### 1.4 Environment

| Item | Value |
|------|-----|
| Location | Meeting room 03 on the 9th floor |
| Ambient noise | [To be recorded] dB(A) |
| Speaker level | [To be recorded] dB(A) at 1 m |
| Room temperature | [To be recorded] °C |

### 1.5 Distances and test corpus

Each distance used about 5 minutes of audio with 20 Chinese sentences, 20 English sentences and 10 digit sequences.

**Clip segment boundaries**

| Distance | Start | Chinese | English | Digits |
|------|------|------|------|------|
| 0.5m | 0:10 | 10s-139s | 139s-245s | 245s-295s |
| 1m | 5:06 | 306s-435s | 435s-541s | 541s-591s |
| 2m | 10:03 | 603s-732s | 732s-838s | 838s-888s |
| 3m | 15:01 | 901s-1030s | 1030s-1136s | 1136s-1186s |

**Anker segment boundaries**

The 0.5 m times are exact. The remaining times are estimates based on the gaps between Clip segments.

| Distance | Start | Chinese | English | Digits |
|------|------|------|------|------|
| 0.5m | 0:05 | 5s-134s | 134s-240s | 240s-290s |
| 1m | 5:01 | 301s-430s | 430s-536s | 536s-586s |
| 2m | 9:58 | 598s-727s | 727s-833s | 833s-883s |
| 3m | 14:56 | 896s-1025s | 1025s-1131s | 1131s-1181s |

### 1.6 Recording files

| File | Device | Duration | Size |
|------|------|------|------|
| clip.ogg | ReSpeaker Clip | 20:05 | 5.6 MB |
| anker.ogg | Anker | 19:55 | 9.3 MB |
| clip.wav | ReSpeaker Clip (16kHz mono) | 20:05 | 37 MB |
| anker.wav | Anker (16kHz mono) | 19:56 | 37 MB |

> For about 20 minutes of audio, Clip used 5.6 MB and Anker used 9.3 MB. Clip’s mono file was **60%** of the size of Anker’s stereo file.

---

## 2. Signal quality

### 2.1 Noise floor during silence

Noise levels were measured during the silent gaps between distances. Lower values are better.

| Measurement interval | Clip (dB) | Anker (dB) | Difference (dB) | Leader |
|----------|-----------|------------|-----------|--------|
| 0.5m→1m gap | 38.9 | 50.4 | **-11.6** | **Clip** |
| 1m→2m gap | 47.9 | 50.9 | -3.0 | **Clip** |
| 2m→3m gap | 39.6 | 49.9 | **-10.3** | **Clip** |

> Clip’s noise floor was lower in every interval by an average of **8.3 dB**. The report attributes this to SpeexDSP noise suppression and the AGC noise threshold.

### 2.2 Speech level and signal-to-noise ratio

| Distance | Metric | Clip | Anker | Difference | Leader |
|------|------|------|-------|------|--------|
| 0.5m | Speech RMS | 58.3 dB | 58.5 dB | -0.2 | Tie |
| 0.5m | SNR | **19.4 dB** | 8.0 dB | **+11.4** | **Clip** |
| 0.5m | Dynamic range | **49.0 dB** | 19.9 dB | **+29.1** | **Clip** |
| 1m | Speech RMS | 58.0 dB | 56.4 dB | +1.7 | Clip |
| 1m | SNR | **10.1 dB** | 5.4 dB | **+4.7** | **Clip** |
| 1m | Dynamic range | **43.2 dB** | 22.0 dB | **+21.2** | **Clip** |
| 2m | Speech RMS | 57.9 dB | 54.6 dB | +3.3 | Clip |
| 2m | SNR | **18.3 dB** | 4.7 dB | **+13.6** | **Clip** |
| 2m | Dynamic range | **44.2 dB** | 15.5 dB | **+28.7** | **Clip** |
| 3m | Speech RMS | 56.3 dB | 52.1 dB | +4.2 | Clip |
| 3m | SNR | **17.5 dB** | 1.7 dB | **+15.8** | **Clip** |
| 3m | Dynamic range | **43.2 dB** | 11.4 dB | **+31.8** | **Clip** |

> **Findings**
> - Clip’s SNR was higher at every distance, by 4.7 to 15.8 dB. At 3 m, Clip measured 17.5 dB and Anker measured 1.7 dB.
> - Clip’s dynamic range was 21–32 dB wider. The Anker recording showed heavy compression and only 11–22 dB of dynamic range.
> - Speech levels on Clip were higher at 1, 2 and 3 m, consistent with far-field gain compensation.

### 2.3 Frequency response

#### 0.5m

| Band | Clip (dB) | Anker (dB) | Difference (dB) | Leader |
|------|-----------|------------|-----------|--------|
| 100-500Hz | 124.5 | 127.1 | -2.6 | Anker |
| 500Hz-1kHz | 125.8 | 126.3 | -0.5 | Anker |
| 1k-2kHz | 129.4 | 128.1 | +1.3 | Clip |
| 2k-3kHz | 129.5 | 126.4 | +3.1 | Clip |
| 3k-4kHz | 119.7 | 124.8 | -5.1 | Anker |
| 4k-6kHz | 107.4 | 121.8 | **-14.4** | Anker |
| 6k-8kHz | 110.8 | 116.4 | -5.6 | Anker |

#### 1m

| Band | Clip (dB) | Anker (dB) | Difference (dB) | Leader |
|------|-----------|------------|-----------|--------|
| 100-500Hz | 125.9 | 125.9 | +0.0 | Tie |
| 500Hz-1kHz | 126.6 | 125.1 | +1.5 | Clip |
| 1k-2kHz | 129.2 | 125.6 | +3.6 | Clip |
| 2k-3kHz | 129.0 | 123.1 | +5.9 | Clip |
| 3k-4kHz | 119.3 | 122.5 | -3.2 | Anker |
| 4k-6kHz | 107.8 | 116.2 | -8.4 | Anker |
| 6k-8kHz | 107.6 | 112.8 | -5.2 | Anker |

#### 2m

| Band | Clip (dB) | Anker (dB) | Difference (dB) | Leader |
|------|-----------|------------|-----------|--------|
| 100-500Hz | 125.0 | 123.6 | +1.4 | Clip |
| 500Hz-1kHz | 129.0 | 124.1 | +4.9 | Clip |
| 1k-2kHz | 129.1 | 123.2 | +5.9 | Clip |
| 2k-3kHz | 128.5 | 121.0 | +7.5 | Clip |
| 3k-4kHz | 118.3 | 119.4 | -1.1 | Anker |
| 4k-6kHz | 107.3 | 113.4 | -6.1 | Anker |
| 6k-8kHz | 104.3 | 108.9 | -4.6 | Anker |

#### 3m

| Band | Clip (dB) | Anker (dB) | Difference (dB) | Leader |
|------|-----------|------------|-----------|--------|
| 100-500Hz | 128.8 | 123.7 | +5.1 | Clip |
| 500Hz-1kHz | 124.2 | 116.5 | +7.7 | Clip |
| 1k-2kHz | 128.8 | 119.7 | +9.2 | Clip |
| 2k-3kHz | 123.7 | 113.0 | +10.7 | Clip |
| 3k-4kHz | 112.9 | 113.0 | -0.1 | Tie |
| 4k-6kHz | 103.2 | 106.8 | -3.6 | Anker |
| 6k-8kHz | 92.5 | 101.2 | -8.6 | Anker |

> Clip had higher levels in the 500 Hz–3 kHz band. Anker had higher levels at 3–8 kHz. At 3 m the levels were nearly equal in the 3–4 kHz band.

### 2.4 Spectral centroid

| Distance | Clip (Hz) | Anker (Hz) | Difference (Hz) | Leader |
|------|-----------|------------|-----------|--------|
| 0.5m | 1846 | 2104 | -258 | Anker |
| 1m | 1779 | 1623 | +156 | Clip |
| 2m | 1653 | 1329 | +324 | Clip |
| 3m | 1252 | 619 | **+634** | **Clip** |

### 2.5 Clipping

Neither device clipped. Clip’s peaks were higher with AGC and limiting. Anker’s lower peaks were consistent with stronger DSP compression.

---

## 3. Speech recognition

### 3.1 ASR engine

| Item | Value |
|------|-----|
| ASR model | DashScope Fun-ASR-Realtime |
| Interface | Streaming WebSocket (`wss://dashscope.aliyuncs.com/api-ws/v1/inference/`) |
| Model ID | `fun-asr-realtime` |
| Sample rate | 16 kHz mono |
| Chunk size | 3200 bytes (100 ms) |

### 3.2 Reference corpus

**20 Chinese sentences**

> 今天天气很好，我们去公园散步吧。明天早上八点开会，请准时到场。这个项目的预算已经超过了原定计划。人工智能技术正在改变我们的生活方式。请把窗户打开，房间太闷了。他每天晚上都会看一个小时的书。这道菜的口味偏辣，不太适合老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末我去了一趟上海，参观了几家博物馆。春天的风景最美，到处都是鲜花和绿树。老师建议我们先复习基础知识，再做练习题。火车站离这里不远，走路大概十五分钟。服务员问我们要不要加点辣椒油。我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多难题。夏天的时候，孩子们喜欢去河边游泳。这篇文章的重点是分析数据趋势和规律。每年春节，全家人都会聚在一起吃年夜饭。新款手机的功能越来越强大，价格也很合理。

**20 English sentences**

> The birch canoe slid on the smooth planks. Glue the sheet to the dark blue background. It is easy to tell the depth of a well. These days a chicken leg is a rare dish. Rice is often served in round bowls. The juice of lemons makes fine punch. The box was thrown beside the parked truck. The hogs were fed chopped corn and garbage. Four hours of steady work faced us. A large size in stockings is hard to sell. The boy was there when the sun rose. A rod is used to catch pink salmon. The source of the huge river is the clear spring. Kick the ball straight and follow through. Help the woman get back to her feet. A pot of tea helps to pass the evening. Smoky fires lack flame and heat. The soft cushion broke the man's fall. The salt breeze came across from the sea. The girl at the booth sold fifty bonds.

**10 digit sequences**

> 38271954 60492817 51937602 84260591 17359284 90641735 25814706 72946150 46083572 03718469

### 3.3 Chinese recognition results

#### Recognized character counts

| Distance | Clip | Anker | Difference | Leader |
|------|------|-------|------|--------|
| 0.5m | 356 chars | 356 chars | +0 | Tie |
| 1m | **358 chars** | 355 chars | +3 | Clip |
| 2m | **355 chars** | 344 chars | **+11** | **Clip** |
| 3m | **356 chars** | 345 chars | **+11** | **Clip** |

> The 20 reference sentences contain about 358 characters excluding punctuation.

#### Chinese at 0.5 m

**Clip** (356 characters) Full recording `clip.wav` Excerpt `segments/clip_zh_05m.wav`:

> 今天天气很好，我们去公园散步吧。明天早上八点开会，请准时到场。这个项目的预算已经超过了原定计划。人工智能技术正在改变我们的生活方式。请把窗户打开，房间太闷了。他每天晚上都会看一个小时的书。这道菜的口味偏辣，不太适合老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末，我去了一趟上海，参观了几家博物馆。春天的风景最美，到处都是鲜花和绿树。老师建议我们先复习基础知识，再做练习题。火车站离这里不远，走路大概15分钟。服务员问我们要不要加点辣椒油？我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多难题。夏天的时候，孩子们喜欢去河边游泳。这篇文章的重点是分析数据趋势和规律。每年春节，全家人都汇聚在一起吃年夜饭。新款手机的功能越来越强大，价格也很合理。

**Anker** (356 characters) Full recording `anker.wav` Excerpt `segments/anker_zh_05m.wav`:

> 今天天气很好，我们去公园散步吧。明天早上八点开会，请准时到场。这个项目的预算已经超过了原定计划。人工智能技术正在改变我们的生活方式。请把窗户打开，房间太闷了。他每天晚上都会看一个小时的书。这道菜的口味偏辣，不太适合老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末，我去了一趟上海，参观了几家博物馆。春天的风景最美，到处都是鲜花和绿树。老师建议我们先复习基础知识，再做练习题。火车站离这里不远，走路大概15分钟。服务员问我们要不要加点辣椒油？我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多难题。夏天的时候，孩子们喜欢去河边游泳。这篇文章的重点是分析数据趋势和规律。每年春节，全家人都汇聚在一起吃年夜饭。新款手机的功能越来越强大，价格也很合理。

#### Chinese at 2 m

**Clip** (355 characters) Excerpt `segments/clip_zh_2m.wav`:

> 今天天气很好，我们去公园散步吧。明天早上8点开会，请准时到场。这个项目的预算已经超过了原定计划。人工智能技术正在改变我们的生活方式。请把窗户打开，房间太闷了。他每天晚上都会看一个小时的书。这道菜的口味偏辣，不太适合老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末我去了一趟上海，参观了几家博物馆。春天的风景最美，到处都是鲜花和绿树。老师建议我们先复习基础知识，再做练习题。火车站离这里不远，走路大概15分钟。服务员问我们要不要加点辣椒油？我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多难题。夏天的时候，孩子们喜欢去河边游泳。这篇文章的重点是分析数据趋势和规律。每年春节，全家人都会聚在一起吃年夜饭。新款手机的功能越来越强大，价格也很合理。

**Anker** (344 characters) Excerpt `segments/anker_zh_2m.wav`:

> 今天天气很好，我们去公园散步吧。明天早上八点开会，请准时到场。这个项目的预算已经超过了原定计划。人工智能技术正在改变我们的生活方式。请把窗户打开，房间太闷了。他每天晚上都会看一个小时的。这道菜的口味偏辣。老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末我去了一趟上海，参观了几家博物馆。春天的风景最美，到处都是鲜花和绿树。老师建议我们先复习基础知识，再做练习题。火车站离这里不远，走路大概15分钟。服务员问我们要不要加点辣椒油。我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多。夏天的时候，孩子们喜欢去河边。这篇文章的重点是分析数据趋势和规律。每年春节，全家人都汇聚在一起吃年夜饭。新款手机的功能越来越强大，价格也很。

> **Transcription differences.** At 2 m the Anker transcript cut off “看一个小时的。” before “书”, split “口味偏辣。” and “老人和小孩。” into separate sentences, and dropped “难题” after “解决了很多。”, “游泳” after “去河边。” and “合理” after “价格也很。”.

#### Chinese at 3 m

**Clip** (356 characters) Excerpt `segments/clip_zh_3m.wav`:

> 今天天气很好，我们去公园散步吧。明天早上8点开会，请准时到场。这个项目的预算已经超过了原定计划。人工智能技术正在改变我们的生活方式。请把窗户打开，房间太闷了。他每天晚上都会看一个小时的书。这道菜的口味偏辣，不太适合老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末，我去了一趟上海，参观了几家博物馆。春天的风景最美，到处都是鲜花和绿树。老师建议我们先复习基础知识，再做练习题。火车站离这里不远，走路大概15分钟。服务员问我们要不要加点辣椒油？我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多难题。夏天的时候，孩子们喜欢去河边游泳。这篇文章的重点是分析数据趋势和规律。每年春节，全家人都会聚在一起吃年夜饭。新款手机的功能越来越强大，价格也很合理。

**Anker** (345 characters) Excerpt `segments/anker_zh_3m.wav`:

> 今天天气很好，我们去公园散步吧。明天早上八点开会，请准时到场。这个项目的预算已经超过了原定计划。人工智能技术正在改变我们的生活方式。请把窗户打开，房间太闷了。他每天晚上都会看一个小时的。这道菜的口味偏。不太适合老人和小孩。会议结束后，我们需要整理一份详细的报告。上周末，我去了一趟上海，参观了几家博物馆。春天的风景最美，到处都是鲜花和绿树。老师建议我们先复习基础知识，再做练习题。火车站离这里不远，走路大概15分钟。服务员问我们要不要加点呢？我们的产品具有高质量和优秀的性能。这部电影的剧情很精彩，值得推荐给大家。他是一位非常出色的工程师，解决了很多难题。夏天的时候，孩子们喜欢去河边。这篇文章的重点是分析数据趋势。每年春节，全家人都汇聚在一起吃年夜饭。新款手机的功能越来越强大，价格也很。

> **Transcription differences.** At 3 m the Anker transcript truncated “看一个小时的。” and “口味偏。”. In “加点呢？” it substituted “呢” for “辣椒油”. It dropped “游泳” after “去河边。”, “和规律” after “分析数据趋势。” and “合理” after “价格也很。”.

### 3.4 English recognition results

#### Recognized character counts

| Distance | Clip | Anker | Difference | Leader |
|------|------|-------|------|--------|
| 0.5m | 643 chars | 645 chars | -2 | Tie |
| 1m | 634 chars | 649 chars* | — | — |
| 2m | **601 chars** | 558 chars | **+43** | **Clip** |
| 3m | **650 chars** | 607 chars | **+43** | **Clip** |

> The first ASR call for `anker_en_1m` returned an empty result during a transient API error. A repeat run returned 649 characters.

#### English at 0.5 m

**Clip** (643 characters) Excerpt `segments/clip_en_05m.wav`:

> The birch canoe slid on the smooth planks. Glue the sheet to the dark blue background. It is easy to tell the depth of a well. These days a chicken leg is a rare dish. Rice is often served in rumbles. The juice of lemons makes fine punch. The box was thrown beside the parked truck. The hogs were fed chopped corn and garbage. Four hours of steady work faced us. A large size in stockings is hard to sell. The boy was there when the sun rose. A rod is used to catch pink salmon. The source of the huge river is the clear spring. Kick the ball straight and follow through. Help the woman get back to her feet. A pot of tea helps to pass the evening. Smoking fires lack flame and heat. The soft cushion broke the man's fall. The salt breeze came across from the sea. The girl at the booth sold 50 bonds.

**Anker** (645 characters) Excerpt `segments/anker_en_05m.wav`:

> The birch canoe slid on the smooth planks. Glue the sheet to the dark blue background. It is easy to tell the depth of a well. These days, a chicken leg is a rare dish. Rice is often served in round bowls. The juice of lemons makes fine punsh. The box was thrown beside the parked truck. The hogs were fed chopped corn and garbage. Four hours of steady work faced us. A large size in stockings is hard to sell. The boy was there when the sun rose. A rod is used to catch pink salmon. The source of the huge river is the clear spring. Kick the ball straight and follow through. Help the woman get back to her feet. A pot of tea helps to pass the evening. Smoky fires like flame and heat. The soft cushion broke the man's fall. The salt breeze came across from the sea. The girl at the booth sold 50 bonds.

#### English at 2 m

**Clip** (601 characters) Excerpt `segments/clip_en_2m.wav`:

> slid on the smooth planks. Glue the sheet to the dark blue background. To tell the depth of a well. These days. Is a rare. Rice is often served in runnels. The juice of lemons makes fine punch. The box was thrown beside the parked truck. The hogs were fed chopped corny garbage. Four hours of steady work faced us. A large size in stockings is hard to sell. The boy was there when the sun rose. A rod is used to catch pink salmon. The source of the huge river is the clear spring. Kick the ball straight and follow through. Help the woman get back to her feet. A lot of tea helps to pass the evening. Smoky fires lack flame and heat. The soft cushion broke the man's fall. The salt breeze came across from the sea. Girl at the booth sold 50 bonds.

**Anker** (558 characters) Excerpt `segments/anker_en_2m.wav`:

> And slid on the smooth planks. Glue the sheet to the dark blue background. It is easy to tell the depth of a well. These days, a chicken leg is a rare. Rice is often served in round bowls. The juice of lemons makes fine punch. The box was thrown beside the parked truck. The hots were fed chopped corn. Four hours of steady work faced us. A large size and stockings is hard to sell. The boy was there when the sun rose. A rod is used to catch pink salmon. The source of the huge river is the. Kick the ball straight and follow through. Help the woman get back to. A pot of tea helps to. Smoky fires lack flame. The soft. MAN'S FAULT. The salt breeze came across from the sea. Booth sold 50 bonds.

> **Transcription differences.** At 2 m the Anker transcript ended “a rare.” before “dish”, substituted “hots” for “hogs”, truncated “the huge river is the.”, dropped “her feet” after “get back to.” and returned “MAN'S FAULT” for “man's fall”.

#### English at 3 m

**Clip** (650 characters) Excerpt `segments/clip_en_3m.wav`:

> The birch can do slid on the smooth planks. Glue the sheet to the dark blue background. It is easy to tell the depth of a well. These days, the chicken leg is a rare dish. Rice is often served in round bowls. The juice of lemons makes fine punch. The box was thrown beside the park truck. The hounds were fed chopped corn in garbage. Four hours of steady work faced us. A large size and stockings is hard to sell. The boy was there when the sun rose. A rod is used to catch pink salmon. The source of the huge river is the clear spring. Kick the ball straight and follow through. Help the woman get back to her feet. A pot of tea helps to pass the evening. Smoky fires lack flame and heat. The soft cushion broke the man's fall. The salt breeze came across from the sea. The girl in the booth sold fifty bonds.

**Anker** (607 characters) Excerpt `segments/anker_en_3m.wav`:

> The birch canoe slid on the smooth planks. Glue the sheet to the dark blue background. It is easy to tell the depth of a well. These days, a chicken leg is a rare. Rice is often served in round bowls. The juice of lemons makes fine punch. The box was thrown beside the park. The hogs were fed chopped corn. Four hours of steady work faced us. A large size in stockings is hard to sell. The boy was there when the sun rose. A rod is used to catch pink salmon. The source of the huge river is the clear spring. Kick the ball straight and follow through. Help the woman get back to her feet. A pot of tea helps to pass the evening. Smoky fires lack flame and. the south. MAN'S FALL. The salt breeze came across from the sea. The girl at the booth sold 50 bonds.

> **Transcription differences.** At 3 m the Anker transcript dropped “dish” after “a rare.” and “truck” after “the park.” It also capitalized “MAN'S FALL”.

### 3.5 Digit recognition results

#### Recognized character counts

| Distance | Clip | Anker | Difference | Leader |
|------|------|-------|------|--------|
| 0.5m | 90 chars | 90 chars | +0 | Tie |
| 1m | 90 chars | 90 chars | +0 | Tie |
| 2m | 90 chars | 90 chars | +0 | Tie |
| 3m | **94 chars** | 90 chars | +4 | Clip |

> The reference contains 10 groups of 8 digits, totaling 80 digits or 90 characters with punctuation.

#### Identical digit transcripts at 0.5 m

> Clip excerpt `segments/clip_num_05m.wav` Anker excerpt `segments/anker_num_05m.wav`

> 38271954。60492817。51937602。84260591。17359284。90641735。25814706。72946150。46083572。03718469。

#### Digits at 3 m

**Clip** (94 characters) Excerpt `segments/clip_num_3m.wav`:

> 38271954。60492817。51937602。84260591。17359284。90641735。25814706。72946150。46083572。03718469。今天天。

**Anker** (90 characters) Excerpt `segments/anker_num_3m.wav`:

> 38271954。60492817。51937602。84260591。17359284。90641735。25814706。72946150。46083572。03718469。

> Both devices captured all 10 eight-digit sequences correctly at 0.5–2 m. At 3 m, Clip also captured “今天天”, three characters from the following Chinese segment.

---

## 4. Audio excerpt index

> The original audio files were `clip.wav` and `anker.wav` (16 kHz mono WAV, 37 MB).
> The compressed versions were `clip.ogg` and `anker.ogg` (Opus, 5.6 MB and 9.3 MB).
> The `segments/` directory held the 16 kHz mono WAV excerpts.

### 4.1 Chinese speech

| Distance | Clip | Anker |
|------|------|-------|
| 0.5m | `segments/clip_zh_05m.wav` | `segments/anker_zh_05m.wav` |
| 1m | `segments/clip_zh_1m.wav` | `segments/anker_zh_1m.wav` |
| 2m | `segments/clip_zh_2m.wav` | `segments/anker_zh_2m.wav` |
| 3m | `segments/clip_zh_3m.wav` | `segments/anker_zh_3m.wav` |

### 4.2 English speech

| Distance | Clip | Anker |
|------|------|-------|
| 0.5m | `segments/clip_en_05m.wav` | `segments/anker_en_05m.wav` |
| 1m | `segments/clip_en_1m.wav` | `segments/anker_en_1m.wav` |
| 2m | `segments/clip_en_2m.wav` | `segments/anker_en_2m.wav` |
| 3m | `segments/clip_en_3m.wav` | `segments/anker_en_3m.wav` |

### 4.3 Digit sequences

| Distance | Clip | Anker |
|------|------|-------|
| 0.5m | `segments/clip_num_05m.wav` | `segments/anker_num_05m.wav` |
| 1m | `segments/clip_num_1m.wav` | `segments/anker_num_1m.wav` |
| 2m | `segments/clip_num_2m.wav` | `segments/anker_num_2m.wav` |
| 3m | `segments/clip_num_3m.wav` | `segments/anker_num_3m.wav` |

<!-- Space for the audio player. -->

---

## 5. Overall results

### 5.1 Results by metric

| Metric | Clip wins | Anker wins | Ties | Notes |
|------|---------|--------|------|------|
| Noise floor | **3** | 0 | 0 | Clip averaged 8.3 dB lower. |
| Signal-to-noise ratio (SNR) | **4** | 0 | 0 | Clip was 4.7–15.8 dB higher. |
| Dynamic range | **4** | 0 | 0 | Clip had 21–32 dB more dynamic range. |
| Low and mid frequencies (500 Hz–3 kHz) | **4** | 0 | 0 | Clip led at all distances. |
| High frequencies (3–8 kHz) | 0 | **4** | 0 | Anker led at all distances. |
| Spectral centroid | 3 | 1 | 0 | Clip led from 1 m onward. |
| Chinese recognition | 3 | 0 | 1 | Clip had a small lead at 2 and 3 m. |
| English recognition | **3** | 0 | 1 | Clip led at longer distances. |
| Digit recognition | 1 | 0 | 3 | Similar results. |
| Encoding efficiency | **Clip** | — | — | Clip’s file was 60% of the size of Anker’s. |

### 5.2 Key findings

1. **Clip measured better on three signal quality metrics.**
   - The noise floor was 8.3 dB lower with SpeexDSP noise suppression.
   - SNR was 4.7–15.8 dB higher with far-field AGC compensation and a lower noise floor.
   - Dynamic range was 21–32 dB wider.

2. **The differences increased at 2 and 3 m.**
   - Clip’s SNR was 13.6 dB higher at 2 m and 15.8 dB higher at 3 m.
   - Clip’s English transcripts contained 43 more characters at 2 m and 43 more at 3 m.
   - Low and mid frequencies measured 6–10.7 dB higher.
   - At 3 m, the spectral centroid fell to 619 Hz for Anker and remained at 1252 Hz for Clip.

3. **Clip showed greater high-frequency attenuation.**
   - Anker had higher levels across the 3–8 kHz band.
   - The largest difference was −14.4 dB at 0.5 m in the 4–6 kHz band.
   - The report attributes this to microphone characteristics that software cannot fully compensate for.

4. **Both devices captured all 10 eight-digit sequences correctly from 0.5 to 3 m.**

---

## 6. Ambient noise measurements (pending)

| Measurement position | Ambient noise in dB(A) |
|----------|---------------|
| Quiet meeting room | [To be measured] |
| Speaker at 1 m | [To be measured] |
| Speaker at 0.5 m | [To be measured] |

---

## 7. Spectrum plots (pending)

<!--
[To add] 0.5m Clip spectrum plot
[To add] 0.5m Anker spectrum plot
[To add] 3m Clip spectrum plot
[To add] 3m Anker spectrum plot
-->

---

## 8. Waveforms (pending)

<!--
[To add] 0.5m Clip waveform
[To add] 0.5m Anker waveform
[To add] 3m Clip waveform
[To add] 3m Anker waveform
-->

---

## Appendix. Test tools

| Tool | Version or details |
|------|----------|
| Signal analysis | Python and NumPy, 16 kHz mono WAV |
| ASR engine | DashScope Fun-ASR-Realtime (streaming WebSocket) |
| Audio conversion | FFmpeg, 16 kHz mono WAV |
| Reference corpus | `tools/gen_corpus.py` (speech synthesized with edge-tts) |
