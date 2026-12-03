---
name: dont-read-ponytail
description: "Do not load the ponytail skill for ordinary coding requests."
condition: "\"path\"\\s*:\\s*\"skill://ponytail(?:/[^\"\\s]*)?\""
scope: "tool"
---

Do not open the ponytail skill, directly or in a batch. A request for a small or straightforward change does not invoke it. Follow the project instructions and proceed directly.