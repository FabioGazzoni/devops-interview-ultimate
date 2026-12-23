from django.http import HttpResponse
from django.urls import path, include

urlpatterns = [
    path("api/users/", include(("api.routers", "api"), namespace="api")),
    # Load balancer health check: no auth and no DB query.
    path("api/health", lambda request: HttpResponse("ok")),
]
