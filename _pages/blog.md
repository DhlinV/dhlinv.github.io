---
layout: default
permalink: /blog/
title: blog
nav: true
nav_order: 3
body_class: blog-page
---

<div class="research-blog">
  <h1 class="blog-heading">Blog</h1>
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
