/* Documentation site behavior: mobile menu, on-page TOC, consent settings,
   and lazy loading for content images. */
(function () {
	'use strict';

	function slugify(text, used) {
		var base = text.toLowerCase().trim()
			.replace(/[^\p{L}\p{N}]+/gu, '-')
			.replace(/^-+|-+$/g, '') || 'section';
		var slug = base;
		var n = 2;
		while (used[slug]) {
			slug = base + '-' + n;
			n += 1;
		}
		used[slug] = true;
		return slug;
	}

	function setupMenu() {
		var toggle = document.querySelector('.menu-toggle');
		if (!toggle) {
			return;
		}
		var text = toggle.querySelector('.menu-text');
		function setOpen(open) {
			document.body.classList.toggle('nav-open', open);
			toggle.setAttribute('aria-expanded', open ? 'true' : 'false');
			if (text) {
				text.textContent = open ? toggle.getAttribute('data-close') : toggle.getAttribute('data-menu');
			}
		}
		toggle.addEventListener('click', function () {
			setOpen(!document.body.classList.contains('nav-open'));
		});
		document.addEventListener('keydown', function (event) {
			if (event.key === 'Escape' && document.body.classList.contains('nav-open')) {
				setOpen(false);
				toggle.focus();
			}
		});
	}

	function setupToc() {
		var content = document.querySelector('.docs-content');
		var toc = document.getElementById('docs-toc');
		var list = document.getElementById('toc-list');
		if (!content || !toc || !list) {
			return;
		}
		var headings = Array.prototype.filter.call(
			content.querySelectorAll('h2, h3'),
			function (heading) { return heading.textContent.trim().length > 0; }
		);
		if (headings.length < 2) {
			toc.hidden = true;
			document.body.classList.add('no-toc');
			return;
		}
		var used = {};
		headings.forEach(function (heading) {
			if (!heading.id) {
				heading.id = slugify(heading.textContent, used);
			} else {
				used[heading.id] = true;
			}
			var item = document.createElement('li');
			item.className = heading.tagName === 'H3' ? 'toc-h3' : 'toc-h2';
			var link = document.createElement('a');
			link.href = '#' + heading.id;
			link.textContent = heading.textContent.trim();
			item.appendChild(link);
			list.appendChild(item);
		});
	}

	function setupConsent() {
		var banner = document.getElementById('analytics-consent');
		var settings = document.querySelector('[data-cookie-settings]');
		var state = window.MAD_ANALYTICS_CONSENT;
		var key = 'mad-analytics-consent';
		var returnFocus = null;

		if (!banner) {
			return;
		}

		function openBanner(focus) {
			banner.hidden = false;
			if (focus) {
				var first = banner.querySelector('button');
				if (first) {
					first.focus();
				}
			}
		}

		function choose(value) {
			try {
				window.localStorage.setItem(key, value);
			} catch (e) {}
			if (typeof window.gtag === 'function') {
				window.gtag('consent', 'update', { 'analytics_storage': value });
			}
			banner.hidden = true;
			if (returnFocus) {
				returnFocus.focus();
				returnFocus = null;
			}
		}

		banner.addEventListener('click', function (event) {
			var button = event.target.closest('[data-consent]');
			if (button) {
				choose(button.getAttribute('data-consent'));
			}
		});

		if (settings) {
			settings.addEventListener('click', function (event) {
				event.preventDefault();
				try {
					window.localStorage.removeItem(key);
				} catch (e) {}
				returnFocus = settings;
				openBanner(true);
			});
		}

		if (state && state.timezoneRequiresConsent && !state.stored) {
			openBanner(false);
		}
	}

	function setupLanguageMenu() {
		var menus = document.querySelectorAll('.lang-menu');
		if (!menus.length) {
			return;
		}
		document.addEventListener('click', function (event) {
			Array.prototype.forEach.call(menus, function (menu) {
				if (!menu.contains(event.target)) {
					menu.removeAttribute('open');
				}
			});
		});
	}

	function setupImages() {
		var content = document.querySelector('.docs-content');
		if (!content) {
			return;
		}
		var first = content.querySelector('img');
		Array.prototype.forEach.call(content.querySelectorAll('img'), function (image) {
			if (image !== first) {
				image.loading = 'lazy';
				image.decoding = 'async';
			}
		});
	}

	function setupScrollRegions() {
		var content = document.querySelector('.docs-content');
		if (!content) {
			return;
		}
		Array.prototype.forEach.call(content.querySelectorAll('pre, table'), function (region) {
			region.tabIndex = 0;
		});
	}

	function init() {
		setupMenu();
		setupToc();
		setupConsent();
		setupLanguageMenu();
		setupImages();
		setupScrollRegions();
	}

	if (document.readyState === 'loading') {
		document.addEventListener('DOMContentLoaded', init);
	} else {
		init();
	}
})();
