resource "aws_cloudwatch_log_group" "app" {
  name              = "/tero/${var.environment}/app"
  retention_in_days = var.environment == "prod" ? 30 : 7

  tags = {
    Name = "${var.name_prefix}-app-logs"
  }
}

resource "aws_cloudwatch_metric_alarm" "rds_high_cpu" {
  alarm_name          = "${var.name_prefix}-rds-high-cpu"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "CPUUtilization"
  namespace           = "AWS/RDS"
  period              = 60
  statistic           = "Average"
  threshold           = 80
  treat_missing_data  = "notBreaching"
  alarm_description   = "Uso promedio de CPU en RDS PostgreSQL superó el 80% durante 2 minutos"

  dimensions = {
    DBInstanceIdentifier = var.db_instance_identifier
  }

  alarm_actions = [var.sns_topic_arn]
  ok_actions    = [var.sns_topic_arn]
}

resource "aws_cloudwatch_metric_alarm" "rds_low_storage" {
  alarm_name          = "${var.name_prefix}-rds-low-storage"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = 1
  metric_name         = "FreeStorageSpace"
  namespace           = "AWS/RDS"
  period              = 60
  statistic           = "Average"
  threshold           = 2147483648
  treat_missing_data  = "notBreaching"
  alarm_description   = "Espacio libre en RDS PostgreSQL por debajo de 2 GiB"

  dimensions = {
    DBInstanceIdentifier = var.db_instance_identifier
  }

  alarm_actions = [var.sns_topic_arn]
  ok_actions    = [var.sns_topic_arn]
}

resource "aws_cloudwatch_metric_alarm" "rds_high_connections" {
  alarm_name          = "${var.name_prefix}-rds-high-connections"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "DatabaseConnections"
  namespace           = "AWS/RDS"
  period              = 60
  statistic           = "Average"
  threshold           = 50
  treat_missing_data  = "notBreaching"
  alarm_description   = "Conexiones activas en RDS PostgreSQL superaron el umbral de 50"

  dimensions = {
    DBInstanceIdentifier = var.db_instance_identifier
  }

  alarm_actions = [var.sns_topic_arn]
  ok_actions    = [var.sns_topic_arn]
}

resource "aws_cloudwatch_log_metric_filter" "http_5xx" {
  name           = "${var.name_prefix}-http-5xx"
  pattern        = "{ $.status >= 500 }"
  log_group_name = aws_cloudwatch_log_group.app.name

  metric_transformation {
    name          = "Http5xxCount"
    namespace     = "Tero/${var.environment}"
    value         = "1"
    default_value = "0"
  }
}

resource "aws_cloudwatch_log_metric_filter" "auth_login_failed" {
  name           = "${var.name_prefix}-auth-login-failed"
  pattern        = "{ $.event = \"auth_login_failed\" }"
  log_group_name = aws_cloudwatch_log_group.app.name

  metric_transformation {
    name          = "AuthLoginFailedCount"
    namespace     = "Tero/${var.environment}"
    value         = "1"
    default_value = "0"
  }
}

resource "aws_cloudwatch_log_metric_filter" "http_request_latency" {
  name           = "${var.name_prefix}-http-request-latency"
  pattern        = "{ $.duration_ms = * && $.service = * }"
  log_group_name = aws_cloudwatch_log_group.app.name

  metric_transformation {
    name       = "RequestLatencyMs"
    namespace  = "Tero/${var.environment}"
    value      = "$.duration_ms"
    unit       = "Milliseconds"
    dimensions = { Service = "$.service" }
  }
}

resource "aws_cloudwatch_log_metric_filter" "http_request_count" {
  name           = "${var.name_prefix}-http-request-count"
  pattern        = "{ $.status = * && $.service = * }"
  log_group_name = aws_cloudwatch_log_group.app.name

  metric_transformation {
    name       = "RequestCount"
    namespace  = "Tero/${var.environment}"
    value      = "1"
    unit       = "Count"
    dimensions = { Service = "$.service" }
  }
}

resource "aws_cloudwatch_metric_alarm" "auth_bruteforce" {
  alarm_name          = "${var.name_prefix}-auth-bruteforce"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  evaluation_periods  = 1
  metric_name         = "AuthLoginFailedCount"
  namespace           = "Tero/${var.environment}"
  period              = 300
  statistic           = "Sum"
  threshold           = 5
  treat_missing_data  = "notBreaching"
  alarm_description   = "Se detectaron 5 o más intentos fallidos de login en el panel admin dentro de 5 minutos"

  alarm_actions = [var.sns_topic_arn]
  ok_actions    = [var.sns_topic_arn]
}

resource "aws_cloudwatch_metric_alarm" "http_5xx" {
  alarm_name          = "${var.name_prefix}-http-5xx"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  evaluation_periods  = 1
  metric_name         = "Http5xxCount"
  namespace           = "Tero/${var.environment}"
  period              = 300
  statistic           = "Sum"
  threshold           = 5
  treat_missing_data  = "notBreaching"
  alarm_description   = "Se registraron 5 o más respuestas HTTP 5xx en los microservicios dentro de 5 minutos"

  alarm_actions = [var.sns_topic_arn]
  ok_actions    = [var.sns_topic_arn]
}

resource "aws_cloudwatch_metric_alarm" "high_latency" {
  alarm_name          = "${var.name_prefix}-ui-high-latency"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "RequestLatencyMs"
  namespace           = "Tero/${var.environment}"
  period              = 300
  extended_statistic  = "p95"
  threshold           = 2000
  treat_missing_data  = "notBreaching"
  alarm_description   = "La latencia p95 del servicio ui superó 2000 ms durante 10 minutos"

  dimensions = {
    Service = "ui"
  }

  alarm_actions = [var.sns_topic_arn]
  ok_actions    = [var.sns_topic_arn]
}

resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "${var.name_prefix}-dashboard"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "metric"
        x      = 0
        y      = 0
        width  = 12
        height = 6
        properties = {
          title  = "RDS PostgreSQL - CPU (%) y Conexiones"
          region = var.aws_region
          stat   = "Average"
          period = 60
          metrics = [
            ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", var.db_instance_identifier],
            ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", var.db_instance_identifier, { yAxis = "right" }]
          ]
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 0
        width  = 12
        height = 6
        properties = {
          title  = "RDS PostgreSQL - Espacio Libre (Bytes)"
          region = var.aws_region
          stat   = "Average"
          period = 60
          metrics = [
            ["AWS/RDS", "FreeStorageSpace", "DBInstanceIdentifier", var.db_instance_identifier]
          ]
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 6
        width  = 12
        height = 6
        properties = {
          title  = "RDS PostgreSQL - Latencia Lectura / Escritura (s)"
          region = var.aws_region
          stat   = "Average"
          period = 60
          metrics = [
            ["AWS/RDS", "ReadLatency", "DBInstanceIdentifier", var.db_instance_identifier],
            ["AWS/RDS", "WriteLatency", "DBInstanceIdentifier", var.db_instance_identifier]
          ]
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 6
        width  = 12
        height = 6
        properties = {
          title  = "Serverless - Alertas Lambda (Invocaciones / Errores)"
          region = var.aws_region
          stat   = "Sum"
          period = 60
          metrics = [
            ["AWS/Lambda", "Invocations", "FunctionName", var.lambda_function_name],
            ["AWS/Lambda", "Errors", "FunctionName", var.lambda_function_name]
          ]
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 12
        width  = 24
        height = 6
        properties = {
          title  = "Aplicación y Seguridad - Errores HTTP 5xx e Intentos Fallidos de Login"
          region = var.aws_region
          stat   = "Sum"
          period = 300
          metrics = [
            ["Tero/${var.environment}", "Http5xxCount"],
            ["Tero/${var.environment}", "AuthLoginFailedCount"]
          ]
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 18
        width  = 12
        height = 6
        properties = {
          title  = "Microservicios - Latencia p95 (ms)"
          region = var.aws_region
          stat   = "p95"
          period = 60
          metrics = [
            ["Tero/${var.environment}", "RequestLatencyMs", "Service", "ui"],
            ["Tero/${var.environment}", "RequestLatencyMs", "Service", "admin"],
            ["Tero/${var.environment}", "RequestLatencyMs", "Service", "catalog"],
            ["Tero/${var.environment}", "RequestLatencyMs", "Service", "cart"],
            ["Tero/${var.environment}", "RequestLatencyMs", "Service", "orders"],
            ["Tero/${var.environment}", "RequestLatencyMs", "Service", "checkout"]
          ]
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 18
        width  = 12
        height = 6
        properties = {
          title  = "Microservicios - Throughput (Requests / min)"
          region = var.aws_region
          stat   = "Sum"
          period = 60
          metrics = [
            ["Tero/${var.environment}", "RequestCount", "Service", "ui"],
            ["Tero/${var.environment}", "RequestCount", "Service", "admin"],
            ["Tero/${var.environment}", "RequestCount", "Service", "catalog"],
            ["Tero/${var.environment}", "RequestCount", "Service", "cart"],
            ["Tero/${var.environment}", "RequestCount", "Service", "orders"],
            ["Tero/${var.environment}", "RequestCount", "Service", "checkout"]
          ]
        }
      }
    ]
  })
}
