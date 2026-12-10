from typing import Any, Optional
from uuid import uuid4

from fastapi import HTTPException
from litellm.integrations.custom_logger import CustomLogger
from litellm.proxy import common_request_processing, proxy_server
from litellm.proxy.utils import ProxyException


class GatewayProxyException(ProxyException):
    def to_dict(self) -> dict:
        result = super().to_dict()
        result["code"] = self.openai_code
        return result


class GatewayHTTPException(HTTPException):
    def __init__(self, message: str, status: int, code: str, error_type: str, request_id: str):
        super().__init__(status_code=status, detail=message, headers={"X-Request-ID": request_id})
        self.error_code = code
        self.type = error_type


_original_from_http = common_request_processing.proxy_exception_from_http_exception


def _from_http_exception(exc: HTTPException, headers: dict) -> ProxyException:
    if isinstance(exc, GatewayHTTPException):
        return GatewayProxyException(
            message=exc.detail,
            type=exc.type,
            param=None,
            code=exc.status_code,
            openai_code=exc.error_code,
            headers={**exc.headers, **headers},
        )
    return _original_from_http(exc, headers)


common_request_processing.proxy_exception_from_http_exception = _from_http_exception


class GatewayCallbacks(CustomLogger):
    @staticmethod
    def _request_id(data: dict) -> str:
        return str(data.get("litellm_call_id") or uuid4().hex)

    @staticmethod
    def _error(data: dict, message: str, status: int, code: str, error_type: str) -> GatewayProxyException:
        return GatewayProxyException(
            message=message,
            type=error_type,
            param=None,
            code=status,
            openai_code=code,
            headers={"X-Request-ID": GatewayCallbacks._request_id(data)},
        )

    async def async_pre_call_hook(
        self,
        user_api_key_dict: Any,
        cache: Any,
        data: dict,
        call_type: str,
    ) -> dict:
        router = proxy_server.llm_router
        model_names = set(router.get_model_names()) if router is not None else set()
        if not model_names:
            raise self._error(
                data,
                "Модели пока не подключены",
                503,
                "no_models_configured",
                "service_unavailable_error",
            )
        if data.get("model") not in model_names:
            raise self._error(
                data,
                "Неизвестная модель",
                404,
                "model_not_found",
                "invalid_request_error",
            )
        return data

    async def async_post_call_failure_hook(
        self,
        request_data: dict,
        original_exception: Exception,
        user_api_key_dict: Any,
        traceback_str: Optional[str] = None,
    ) -> Optional[HTTPException]:
        message = str(original_exception).lower()
        exception_name = type(original_exception).__name__.lower()
        if "timeout" in exception_name or "timeout" in message or "timed out" in message:
            return GatewayHTTPException(
                "Модель не успела ответить",
                504,
                "model_timeout",
                "timeout_error",
                self._request_id(request_data),
            )
        if "ratelimit" in exception_name or "rate limit" in message or "rate_limit" in message:
            return GatewayHTTPException(
                "Слишком много запросов. Повторите позже",
                429,
                "rate_limit_exceeded",
                "rate_limit_error",
                self._request_id(request_data),
            )
        unavailable = (
            "no healthy deployment available",
            "no deployments available",
            "no deployments with tag routing available",
            "connection error",
            "connection refused",
            "connect error",
        )
        if any(text in message for text in unavailable):
            return GatewayHTTPException(
                "Модель временно недоступна. Попробуйте позже",
                503,
                "model_unavailable",
                "service_unavailable_error",
                self._request_id(request_data),
            )
        return None


proxy_handler_instance = GatewayCallbacks()
