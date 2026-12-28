---
layout: default
permalink: /blog/
title: blog
nav: true
nav_order: 3
body_class: blog-page
---

<div class="research-blog">
  <h1 class="blog-heading"><span aria-hidden="true">👋</span> Welcome to Honglin’s Blog</h1>
  <div class="blog-intro" markdown="1">

I’m Honglin, a CS PhD student in UCLA’s [Vision and Autonomy Intelligence Lab (VAIL)](https://vail.cs.ucla.edu/), where I’m teaching robots to navigate city sidewalks. Once I’m happy with my progress, I’d love to work with other kinds of robots too. <span aria-hidden="true">🤖</span>

<span aria-hidden="true">✍️</span> **Why blog now?** Coding agents help me go from “What if I tried this?” to a running experiment much faster than I used to. A conference or journal paper can still take months to publish, and the one detail that could save you a day of debugging might never make the cut.

Say a robot rounds a corner smoothly halfway through training but clips the curb at the final checkpoint. *What changed?* I want to write about it while the details are fresh, even if all I can say so far is “Here’s what I tried.”

I plan to open-source intermediate checkpoints and share the training data whenever I can. When I train on a company’s internal dataset, I have to keep it private, but I can still share the full training logs for both small and large models.

Think of this as my research notebook. I’m still learning, so if I can’t reproduce someone else’s results, I’ll check my own setup before drawing conclusions about their work.

<span aria-hidden="true">📬</span> **Spot a mistake?** Please [email me](mailto:{{ site.email | encode_email }}). I’ll correct the post and, if you’d like, thank you by name.

  </div>

  {% if site.posts.size > 0 %}
  <ol class="dot-timeline blog-timeline">
    {% for post in site.posts %}
    <li{% if post.featured %} class="featured"{% endif %}>
      <a href="{{ post.url | relative_url }}">
        <span class="entry-top">
          <span class="entry-title">{{ post.title }}</span>
          <time datetime="{{ post.date | date: '%Y-%m-%d' }}">{{ post.date | date: '%B %-d, %Y' }}</time>
        </span>
        {% if post.description %}<span class="entry-description">{{ post.description }}</span>{% endif %}
      </a>
    </li>
    {% endfor %}
  </ol>
  {% else %}
  <p class="blog-empty">No posts yet.</p>
  {% endif %}
</div>
