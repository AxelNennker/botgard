from pathlib import Path
from django.conf import settings
from django.conf.urls.i18n import i18n_patterns
from django.contrib import admin
from django.conf.urls import include
from django.urls import re_path, path
from django.views.static import serve as static_serve
from django.contrib.staticfiles.views import serve as staticfiles_serve

from BotGard.views import password_views
from botman.views import index_page


def serve_static(request, path, **kwargs):
    """
    Serve static files in standalone/docker environments without an external Nginx proxy.
    Checks STATIC_ROOT first, then falls back to staticfiles finders.
    """
    if settings.STATIC_ROOT and (Path(settings.STATIC_ROOT) / path).exists():
        return static_serve(request, path, document_root=settings.STATIC_ROOT, **kwargs)
    return staticfiles_serve(request, path, insecure=True, **kwargs)


urlpatterns = i18n_patterns(
    re_path(r'^admin/', admin.site.urls),

    re_path(r'^individual/',    include('individuals.urls')),
    re_path(r'^botman/',        include('botman.urls')),
    re_path(r'^$',              index_page, name="index"),
    re_path(r'^species/',       include('species.urls')),
    re_path(r'^seedcatalog/',   include('seedcatalog.urls')),
    re_path(r'^tickets/',       include('tickets.urls')),
    re_path(r'^labels/',        include('labels.urls')),
    re_path(r'^sidebar/',       include('sidebar.urls')),
    re_path(r'^ajax/',          include('ajax.urls')),
    re_path(r'^geo/',           include('geo.urls')),

    path('generate-reset-password/<int:user_pk>', password_views.generate_password_reset_view, name="generate-reset-password"),
    path('reset-password/<slug:code>', password_views.password_reset_view, name="reset-password"),
)

# Static and media files routes outside of i18n_patterns
urlpatterns += [
    re_path(r'^static/(?P<path>.*)$', serve_static),
    re_path(r'^media/(?P<path>.*)$', static_serve, {'document_root': settings.MEDIA_ROOT}),
]
