# Makefile
.PHONY: up down build shell artisan test

# Запуск окружения
up:
	docker-compose up -d

# Остановка
down:
	docker-compose down

# Пересборка образа
build:
	docker-compose build

# Зайти в контейнер
shell:
	docker exec -it analytics-app sh

# Выполнить artisan команду
artisan:
	docker exec -it analytics-app php artisan $(filter-out $@,$(MAKECMDARGS))

# Прогнать тесты
test:
	docker exec -it analytics-app php artisan test

# Посмотреть логи
logs:
	docker logs -f analytics-app

# Полный рестарт
restart: down up
