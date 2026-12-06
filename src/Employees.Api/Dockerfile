FROM mcr.microsoft.com/dotnet/sdk:8.0 AS build
WORKDIR /src
COPY src/Employees.Api/Employees.Api.csproj src/Employees.Api/
RUN dotnet restore src/Employees.Api/Employees.Api.csproj
COPY src/Employees.Api/ src/Employees.Api/
RUN dotnet publish src/Employees.Api/Employees.Api.csproj -c Release -o /app/publish --no-restore

FROM mcr.microsoft.com/dotnet/aspnet:8.0 AS final
WORKDIR /app
ENV ASPNETCORE_HTTP_PORTS=8080 \
    DOTNET_EnableDiagnostics=1
EXPOSE 8080
USER $APP_UID
COPY --from=build --chown=$APP_UID:$APP_UID /app/publish .
ENTRYPOINT ["dotnet", "Employees.Api.dll"]
